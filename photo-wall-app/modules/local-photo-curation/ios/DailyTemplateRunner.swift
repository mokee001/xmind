import CryptoKit
import Foundation
import ImageIO
import UIKit
import Vision
import WebKit

@available(iOS 17.0, *)
enum DailyTemplateRunner {
  @MainActor private static var running: Task<[String: String], Error>?

  @MainActor static func cancel() { running?.cancel() }

  @MainActor static func start(base: String, token: String, body: String,
                              progress: AsyncStream<String>.Continuation) async throws -> [String: String] {
    defer { progress.finish() }
    guard running == nil else { throw failure("照片模板正在生成，请稍候") }
    let task = Task { try await run(base: base, token: token, body: body, progress: progress) }
    running = task
    defer { running = nil }
    return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
  }

  private static func failure(_ message: String) -> NSError {
    NSError(domain: "DailyTemplate", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
  }

  private static let nativeVersions = ["sticker_model_1": "0.2.5", "colorwalk_model_2": "0.4.0",
                                       "petshare_model_1": "0.3.0", "christmas_model_1": "1.0.0",
                                       "traveljournal_model_1": "1.0.0", "calendar_model_1": "1.0.0",
                                       "dailylife_model_1": "0.5.15", "go_model_1": "1.0.2",
                                       "petplanet_model_1": "1.2.0"]

  private static func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  // Send only bytes or value types across task boundaries. Forward cancellation
  // so that long-running layout work stops between individual photos.
  private static func nativeWork(_ operation: @escaping @Sendable () throws -> Data) async throws -> Data {
    try Task.checkCancellation()
    let worker = Task.detached(priority: .userInitiated) {
      try Task.checkCancellation()
      return try autoreleasepool(invoking: operation)
    }
    return try await withTaskCancellationHandler {
      let result = try await worker.value
      try Task.checkCancellation()
      return result
    } onCancel: { worker.cancel() }
  }

  private struct Material: Decodable {
    let id, key, kind, sha256: String
  }

  private static func christmasArtwork(_ plan: [String: Any], materials: [String: [String: Data]],
                                       layers: [String: Data], nickname: String) throws -> Data {
    guard plan["version"] as? String == nativeVersions["christmas_model_1"],
          let slots = plan["slots"] as? [String: [String: Any]],
          slots.count <= 9, materials["asset"]?.count == 4,
          slots.count == (materials["source"]?.count ?? 0)
    else { throw failure("模板任务不匹配，请重新生成") }
    var processed = [String: Data]()
    for (slot, entry) in slots {
      try Task.checkCancellation()
      guard let pid = entry["candidate_id"] as? String, let raw = materials["source"]?[pid],
            let expected = entry["processedSHA256"] as? String, let subject = entry["hasSubject"] as? Bool
      else { throw failure("模板任务不匹配，请重新生成") }
      // On a resumed job, rebuild any missing local layer from its verified source.
      var bytes = layers[expected]
      if bytes == nil {
        let reply = try ChristmasTemplate.process(raw, spec: ["slot": slot, "hasSubject": subject])
        if let png = reply["png"] as? String { bytes = Data(base64Encoded: png) }
      }
      guard let bytes, digest(bytes) == expected else { throw failure("画面资源读取失败，请重试") }
      processed[slot] = bytes
    }
    return try ChristmasTemplate.render(plan: plan, assets: materials["asset"] ?? [:],
                                        processed: processed, nickname: nickname)
  }

  private static func nativeArtwork(_ composition: Data, template: String,
                                    layers: [String: Data], nickname: String,
                                    download: (String) async throws -> Data) async throws -> Data {
    let counts = template == "petshare_model_1" ? 0...9 : (template == "colorwalk_model_2" ? 0...10 : 1...16)
    guard let record = try JSONSerialization.jsonObject(with: composition) as? [String: Any],
          let plan = record["plan"] as? [String: Any],
          let entries = record["files"] as? [[String: Any]],
          (template == "christmas_model_1" ? 4...13 : counts).contains(entries.count)
    else { throw failure("模板任务不匹配，请重新生成") }
    let planData = try JSONSerialization.data(withJSONObject: plan)
    let files = try JSONDecoder().decode([Material].self, from: JSONSerialization.data(withJSONObject: entries))
    let sticker = template == "sticker_model_1"
    let allowed = template == "christmas_model_1" ? ["asset", "source"]
      : (sticker ? ["asset", "processed"] : ["source"])
    var ids = Set<String>()
    var materials: [String: [String: Data]] = [:]
    // File names are opaque map keys, never filesystem paths or URL components.
    for file in files {
      guard (1...20).contains(file.id.utf8.count), file.id.utf8.allSatisfy({ (48...57).contains($0) }),
            ids.insert(file.id).inserted, !file.key.isEmpty, allowed.contains(file.kind),
            materials[file.kind]?[file.key] == nil, file.sha256.count == 64
      else { throw failure("模板任务不匹配，请重新生成") }
      let bytes = try await download(file.id)
      guard !bytes.isEmpty, digest(bytes) == file.sha256 else { throw failure("画面资源读取失败，请重试") }
      materials[file.kind, default: [:]][file.key] = bytes
    }
    return try await nativeWork { [materials] in
      guard let plan = try JSONSerialization.jsonObject(with: planData) as? [String: Any]
      else { throw failure("模板任务不匹配，请重新生成") }
      do {
        if sticker {
          return try StickerTemplate.render(plan: plan, assets: materials["asset"] ?? [:],
                                            processed: materials["processed"] ?? [:])
        }
        guard plan["version"] as? String == nativeVersions[template] else {
          throw failure("模板任务不匹配，请重新生成")
        }
        if template == "christmas_model_1" {
          return try christmasArtwork(plan, materials: materials, layers: layers, nickname: nickname)
        }
        if template == "petshare_model_1" {
          return try PetShareRenderer.render(plan: plan, sources: materials["source"] ?? [:])
        }
        return try ColorwalkTwo.render(plan: plan, sources: materials["source"] ?? [:]).png
      } catch is CancellationError { throw CancellationError() }
      catch { throw failure("画面资源读取失败，请重试") }
    }
  }

  private static func run(base: String, token: String, body: String,
                          progress: AsyncStream<String>.Continuation) async throws -> [String: String] {
    guard let root = URL(string: base), root.scheme == "https", root.host == "api.mokeedesign.cn",
          !token.isEmpty, var payload = try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
          let template = payload["daily_template"] as? String,
          ["colorwalk_model_1", "cool_model_1"].contains(template) || nativeVersions[template] != nil
    else { throw failure("请先连接设备后再生成") }
    let route = root.appendingPathComponent("api/selection/daily-template")
    let expectedVersion = nativeVersions[template]
    let configuration = URLSessionConfiguration.ephemeral
    if expectedVersion != nil { configuration.urlCache = nil }
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    let deadline = (payload["deadlineAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }

    func request(_ url: URL, body: Data? = nil, type: String = "application/json") async throws -> Data {
      try Task.checkCancellation()
      if let deadline, Date() >= deadline { throw failure("这次等待较久，请重试") }
      let timeout = expectedVersion == nil ? 180 : min(180, max(1, deadline?.timeIntervalSinceNow ?? 180))
      var req = URLRequest(url: url, timeoutInterval: timeout)
      req.setValue(token, forHTTPHeaderField: "X-Account-Token")
      if let body {
        req.httpMethod = "POST"
        req.httpBody = body
        req.setValue(type, forHTTPHeaderField: "Content-Type")
      }
      let (data, response) = try await session.data(for: req)
      try Task.checkCancellation()
      guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
        let detail = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        throw failure(detail?["detail"] as? String ?? "模板服务暂不可用，请稍后重试")
      }
      return data
    }
    func decode(_ data: Data) throws -> [String: Any] {
      guard let job = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            job["contract"] as? String == "daily-template-v1", job["template"] as? String == template,
            expectedVersion == nil || job["version"] as? String == expectedVersion
      else { throw failure("模板任务不匹配，请重新生成") }
      return job
    }
    let petshare = template == "petshare_model_1"
    let christmas = template == "christmas_model_1"
    // Profile text is only used by the local renderer. Do not add it to a cloud job.
    let nickname = payload.removeValue(forKey: "christmasNickname") as? String ?? ""
    var layers = [String: Data]()
    switch template {
    case "christmas_model_1": progress.yield("正在为圣诞限定准备照片…")
    case "petshare_model_1": progress.yield("正在为宠物盯准备照片…")
    case "petplanet_model_1": progress.yield("正在为宠物星球准备照片…")
    default: progress.yield("正在为日常模板准备照片…")
    }
    let requestData = try JSONSerialization.data(withJSONObject: payload)
    var job = try decode(await request(route, body: requestData))
    guard let jobID = job["job_id"] as? String, jobID.count == 64, jobID.allSatisfy(\.isHexDigit)
    else { throw failure("模板任务不匹配，请重新生成") }
    let jobURL = route.appendingPathComponent(jobID)
    if DailyAlbumRunner.templates.contains(template), job["state"] as? String != "completed" {
      guard let info = job["album"] as? [String: Any] else { throw failure("模板任务不匹配，请重新生成") }
      let inputs = try JSONSerialization.data(withJSONObject: info)
      let result = try await DailyAlbumRunner.generate(template: template, inputs: inputs, progress: progress) { path, data, type in
        try await request(jobURL.appendingPathComponent(path), body: data, type: type)
      }
      job = try decode(result)
      guard job["state"] as? String == "completed", job["job_id"] as? String == jobID else {
        throw failure("模板任务不匹配，请重新生成")
      }
    }
    while job["state"] as? String != "completed" {
      try Task.checkCancellation()
      if job["state"] as? String == "failed" {
        return ["terminalError": job["error"] as? String ?? "模板生成未完成，请重试"]
      }
      if job["state"] as? String == "render" {
        let png: Data
        if expectedVersion != nil {
          switch template {
          case "christmas_model_1": progress.yield("正在合成圣诞月历…")
          case "petshare_model_1": progress.yield("正在合成宠物盯画面…")
          case "sticker_model_1": progress.yield("正在合成贴纸画面…")
          default: progress.yield("正在按颜色选片并生成画面…")
          }
          let composition = try await request(jobURL.appendingPathComponent("composition"))
          png = try await nativeArtwork(composition, template: template, layers: layers, nickname: nickname) { id in
            try await request(jobURL.appendingPathComponent("material").appendingPathComponent(id))
          }
        } else {
          progress.yield("正在合成抽象画面…")
          let svg = try await request(jobURL.appendingPathComponent("composition"))
          png = try await DailySVGRenderer.render(svg)
        }
        job = try decode(await request(jobURL.appendingPathComponent("artwork"), body: png, type: "image/png"))
      } else if let next = job["next"] as? [String: Any], let id = next["id"] as? String,
                id.range(of: "^[0-9-]{1,20}$", options: .regularExpression) != nil {
        let data = try await request(jobURL.appendingPathComponent("source").appendingPathComponent(id))
        let result: Data
        let type: String
        if expectedVersion != nil {
          let action = next["action"] as? String
          let sticker = template == "sticker_model_1"
          let evidenceAction = christmas ? "christmas-evidence" : petshare ? "petshare-evidence" : (sticker ? "sticker-evidence" : "captcha-evidence")
          let spec: Data?
          if christmas, action == "christmas-process", let request = next["spec"] as? [String: Any] {
            progress.yield("正在处理圣诞照片…")
            spec = try JSONSerialization.data(withJSONObject: request)
          } else if sticker, action == "sticker-process", let request = next["spec"] as? [String: Any] {
            progress.yield("正在处理贴纸照片…")
            spec = try JSONSerialization.data(withJSONObject: request)
          } else if action == evidenceAction {
            let index = (job["completed_count"] as? Int ?? 0) + 1
            let count = job["candidate_count"] as? Int ?? 0
            switch template {
            case "christmas_model_1": progress.yield("正在分析圣诞照片（\(index)/\(count)）…")
            case "petshare_model_1": progress.yield("正在识别猫狗照片（\(index)/\(count)）…")
            case "sticker_model_1": progress.yield("正在分析贴纸照片（\(index)/\(count)）…")
            default: progress.yield("正在分析颜色照片（\(index)/\(count)）…")
            }
            spec = nil
          } else { throw failure("照片处理任务不匹配，请重试") }
          let evidence = try await nativeWork {
            do {
              var reply: [String: Any]
              if christmas {
                if let spec {
                  guard let request = try JSONSerialization.jsonObject(with: spec) as? [String: Any]
                  else { throw failure("照片处理任务不匹配，请重试") }
                  reply = try ChristmasTemplate.process(data, spec: request)
                } else {
                  reply = try ChristmasTemplate.analyze(data)
                }
                reply["sha256"] = digest(data)
              } else if let spec {
                guard let request = try JSONSerialization.jsonObject(with: spec) as? [String: Any]
                else { throw failure("照片处理任务不匹配，请重试") }
                let (png, meta) = try StickerTemplate.process(data, request: request)
                reply = ["sha256": digest(data), "meta": meta, "png": png?.base64EncodedString() ?? ""]
              } else if petshare {
                reply = try PetShareVision.analyze(data)
                reply["sha256"] = digest(data)
              } else if sticker {
                reply = try StickerTemplate.analyze(data)
                reply["sha256"] = digest(data)
              } else {
                reply = try ColorwalkTwo.analyze(data)
              }
              return try JSONSerialization.data(withJSONObject: reply)
            } catch is CancellationError { throw CancellationError() }
            catch { throw failure("照片分析暂未完成，请重试") }
          }
          // Keep processed photography local. Only report its digest and luminance.
          if christmas, spec != nil {
            guard var receipt = try JSONSerialization.jsonObject(with: evidence) as? [String: Any]
            else { throw failure("照片处理任务不匹配，请重试") }
            if let encoded = receipt.removeValue(forKey: "png") as? String {
              guard let bytes = Data(base64Encoded: encoded), !bytes.isEmpty else {
                throw failure("画面资源读取失败，请重试")
              }
              let key = digest(bytes)
              if layers.count >= 12 { layers.removeAll(keepingCapacity: true) }
              layers[key] = bytes
              receipt["processedSHA256"] = key
            }
            result = try JSONSerialization.data(withJSONObject: receipt)
          } else {
            result = evidence
          }
          type = "application/json"
        } else if next["action"] as? String == "color-evidence" {
          let index = (job["completed_count"] as? Int ?? 0) + 1
          let count = job["candidate_count"] as? Int ?? 0
          progress.yield("正在分析颜色照片（\(index)/\(count)）…")
          result = try await Task.detached(priority: .userInitiated) { try colorEvidence(data) }.value
          type = "application/json"
        } else if next["action"] as? String == "cutout" {
          progress.yield("正在提取抽象模板的入选主体…")
          result = try await Task.detached(priority: .userInitiated) {
            do { return try CoolModelVision.foregroundPNG(original: data, region: CGRect(x: 0, y: 0, width: 1, height: 1)) }
            catch CoolModelVision.Failure.noSubject { return Data() }
          }.value
          type = "image/png"
        } else { throw failure("照片处理任务不匹配，请重试") }
        job = try decode(await request(jobURL.appendingPathComponent("result").appendingPathComponent(id), body: result, type: type))
      } else {
        if expectedVersion != nil && job["next"] != nil && !(job["next"] is NSNull) {
          throw failure("照片处理任务不匹配，请重试")
        }
        switch template {
        case "christmas_model_1": progress.yield("正在为圣诞限定选片…")
        case "petshare_model_1": progress.yield("正在为宠物盯选片…")
        case "sticker_model_1": progress.yield("正在为贴纸选片…")
        case "cool_model_1": progress.yield("云端正在为抽象模板选片…")
        default: progress.yield("正在按颜色选片并生成画面…")
        }
        job = try decode(await request(jobURL.appendingPathComponent("advance"), body: Data("{}".utf8)))
      }
      guard job["job_id"] as? String == jobID else { throw failure("模板任务不匹配，请重新生成") }
    }
    guard let wall = job["wall"] as? [String: Any], let wallID = wall["wall_id"] as? String,
          let image = wall["image_url"] as? String, wall["template"] as? String == template,
          expectedVersion == nil || wall["templateVersion"] as? String == expectedVersion,
          image.hasPrefix("/output/"), !image.contains(".."), !image.contains("?")
    else { throw failure("画面保存未完成，请重试") }
    return ["wallId": wallID, "imagePath": image, "title": wall["title"] as? String ?? "日常", "templateId": template]
  }

  private static func colorEvidence(_ data: Data) throws -> Data {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1024] as CFDictionary)
    else { throw failure("照片读取失败，请重试") }
    let faces = VNDetectFaceRectanglesRequest()
    let animals = VNRecognizeAnimalsRequest()
    let attention = VNGenerateAttentionBasedSaliencyImageRequest()
    let classification = VNClassifyImageRequest()
    let ocr = VNRecognizeTextRequest()
    ocr.recognitionLevel = .accurate
    ocr.recognitionLanguages = ["zh-Hans", "en-US"]
    ocr.usesLanguageCorrection = true
    ocr.minimumTextHeight = 0.003
    try VNImageRequestHandler(cgImage: image).perform([faces, animals, attention, classification, ocr])
    guard let faceResults = faces.results, let animalResults = animals.results,
          let saliency = attention.results?.first, let labels = classification.results,
          let text = ocr.results else { throw failure("照片分析暂未完成，请重试") }
    var strings: [String] = []
    for observation in text {
      guard let candidate = observation.topCandidates(1).first, candidate.confidence >= 0.30
      else { throw failure("照片分析暂未完成，请重试") }
      strings.append(candidate.string.precomposedStringWithCompatibilityMapping)
    }
    let joined = strings.joined(separator: "\n")
    let patterns = ColorwalkPrivacy.patterns
    let range = NSRange(joined.startIndex..<joined.endIndex, in: joined)
    let risk = try patterns.contains { try NSRegularExpression(pattern: $0, options: [.caseInsensitive]).firstMatch(in: joined, range: range) != nil }
    let excluded = Set(["document", "screenshot", "identity_document", "passport", "medical_document", "receipt", "credit_card", "nude", "nudity", "blood", "gore"])
    let unsafeLabel = labels.prefix(20).contains { row in
      row.confidence >= 0.55 && excluded.contains { row.identifier == $0 || row.identifier.hasPrefix($0 + "_") }
    }
    func boxes(_ values: [CGRect]) throws -> [[Double]] {
      try values.map { raw in
        let clipped = raw.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !clipped.isNull, !clipped.isEmpty else { throw failure("照片分析区域无效，请重试") }
        return [Double(clipped.minX), Double(1-clipped.maxY), Double(clipped.width), Double(clipped.height)]
      }
    }
    // Only bounded facts and risk outcomes leave the phone. OCR text is discarded.
    let answer: [String: Any] = ["sha256": SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
      "status": risk || unsafeLabel ? "exclude" : "pass",
      "faces": try boxes(faceResults.map(\.boundingBox)),
      "animals": try boxes(animalResults.map(\.boundingBox)),
      "attention": try boxes((saliency.salientObjects ?? []).map(\.boundingBox))]
    return try JSONSerialization.data(withJSONObject: answer)
  }
}

@available(iOS 17.0, *)
@MainActor private final class DailySVGRenderer: NSObject, WKNavigationDelegate {
  private var continuation: CheckedContinuation<Void, Error>?
  private var web: WKWebView?

  static func render(_ data: Data) async throws -> Data {
    guard let svg = String(data: data, encoding: .utf8), svg.contains("<svg"),
          !svg.lowercased().contains("<script"), !svg.lowercased().contains("<foreignobject"),
          let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows).first(where: \.isKeyWindow)
    else { throw NSError(domain: "DailyTemplate", code: 1, userInfo: [NSLocalizedDescriptionKey: "画面资源读取失败，请重试"]) }
    let renderer = DailySVGRenderer()
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    let web = WKWebView(frame: CGRect(x: -2000, y: 0, width: 450, height: 600), configuration: config)
    renderer.web = web
    web.navigationDelegate = renderer
    web.isOpaque = false
    // This is a print canvas. The host phone's safe area must not shift its origin.
    web.scrollView.contentInsetAdjustmentBehavior = .never
    web.scrollView.contentInset = .zero
    web.scrollView.isScrollEnabled = false
    window.addSubview(web)
    defer { web.stopLoading(); web.removeFromSuperview(); web.navigationDelegate = nil; renderer.web = nil }
    let navigationTimeout = Task { @MainActor in
      try await Task.sleep(for: .seconds(30))
      renderer.finish(NSError(domain: "DailyTemplate", code: 1, userInfo: [NSLocalizedDescriptionKey: "画面资源读取失败，请重试"]))
    }
    defer { navigationTimeout.cancel() }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        renderer.continuation = continuation
        if Task.isCancelled { renderer.finish(CancellationError()); return }
        web.loadHTMLString("<!doctype html><meta name='viewport' content='width=450,initial-scale=1,viewport-fit=cover'><meta http-equiv='Content-Security-Policy' content=\"default-src 'none'; img-src data:; style-src 'unsafe-inline'\"><style>html,body{margin:0;width:450px;height:600px;overflow:hidden}svg{width:450px;height:600px;display:block}</style>" + svg, baseURL: nil)
      }
    } onCancel: {
      Task { @MainActor in renderer.finish(CancellationError()) }
    }
    try Task.checkCancellation()
    web.layoutIfNeeded()
    web.scrollView.setContentOffset(.zero, animated: false)
    let snapshot = WKSnapshotConfiguration()
    snapshot.rect = web.bounds
    snapshot.snapshotWidth = 1800
    let image = try await web.takeSnapshot(configuration: snapshot)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let png = UIGraphicsImageRenderer(size: CGSize(width: 1800, height: 2400), format: format).pngData { _ in
      image.draw(in: CGRect(x: 0, y: 0, width: 1800, height: 2400))
    }
    return png
  }

  private func finish(_ error: Error? = nil) {
    guard let pending = continuation else { return }
    continuation = nil
    if let error { pending.resume(throwing: error) } else { pending.resume() }
  }
  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    finish()
  }
  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    finish(error)
  }
  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    self.webView(webView, didFail: navigation, withError: error)
  }
}
