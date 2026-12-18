import CoreImage
import ExpoModulesCore
import Foundation
import Photos
import UIKit
import Vision
import ImageIO
import UniformTypeIdentifiers

public final class LocalPhotoCurationModule: Module {
  public func definition() -> ModuleDefinition {
    Name("LocalPhotoCuration")
    Events("onPetTrialProgress")
    AsyncFunction("generateDailyTemplateAsync") { (base: String, token: String, request: String) async throws -> [String: String] in
      guard #available(iOS 17.0, *) else { throw DailyTemplateVersionError() }
      // Keep the Expo module on the caller's executor. Only send strings between tasks.
      let (updates, progress) = AsyncStream<String>.makeStream()
      async let result = DailyTemplateRunner.start(base: base, token: token, body: request, progress: progress)
      for await message in updates {
        self.sendEvent("onPetTrialProgress", ["message": message])
      }
      return try await result
    }
    AsyncFunction("cancelDailyTemplateAsync") { () async in
      if #available(iOS 17.0, *) { await DailyTemplateRunner.cancel() }
    }
    AsyncFunction("exchangePhotoKitWorkAsync") { (base: String, token: String, client: String, expires: Double, candidates: String, reserve: Int) throws -> String in
      try PhotoUploadHost.exchange(base, token, client, expires, candidates, reserve)
    }.runOnQueue(PhotoUploadHost.queue)
    AsyncFunction("stopPhotoKitWorkAsync") { () in PhotoUploadHost.stop() }.runOnQueue(PhotoUploadHost.queue)
    AsyncFunction("prunePhotoKitWorkAsync") { () in PhotoUploadHost.prune() }.runOnQueue(PhotoUploadHost.queue)
    AsyncFunction("albumUploadSnapshotAsync") { (base: String, token: String, client: String) async throws -> String in
      try await AlbumTransferQueue.shared.snapshot(base, token, client)
    }
    AsyncFunction("enqueueAlbumUploadAsync") { (base: String, token: String, client: String, uri: String, metadata: String) throws -> String in
      try AlbumTransferQueue.shared.enqueue(base, token, client, uri, metadata)
    }
    AsyncFunction("finishAlbumUploadsAsync") { (ids: [String]) async throws in try await AlbumTransferQueue.shared.finish(ids) }
    AsyncFunction("cancelAlbumUploadsAsync") { () async throws in try await AlbumTransferQueue.shared.cancelAll() }
    AsyncFunction("pruneAlbumUploadsAsync") { () async throws in try await AlbumTransferQueue.shared.prune() }
    AsyncFunction("beginAlbumSliceAsync") { () async in await AlbumTransferQueue.shared.beginSlice() }
    AsyncFunction("endAlbumSliceAsync") { () async in await AlbumTransferQueue.shared.endSlice() }
    AsyncFunction("reviewMomentKeysAsync") { (keys: [String]) -> [[String: Any]] in
      PhotoMomentReview.review(keys)
    }.runOnQueue(PhotoMomentReview.queue)
    AsyncFunction("visibleMomentKeysAsync") { (keys: [String]) -> [[String: Any]] in
      PhotoMomentReview.visible(keys)
    }.runOnQueue(PhotoMomentReview.queue)
    AsyncFunction("momentPortraitAsync") { (key: String, version: Double, box: [Double]) -> String? in
      PhotoMomentReview.portrait(key: key, version: version, box: box)
    }.runOnQueue(PhotoMomentReview.queue)
    AsyncFunction("momentStateDirectoryAsync") { () throws -> String in
      try PhotoMomentReview.stateDirectory()
    }.runOnQueue(PhotoMomentReview.queue)
    AsyncFunction("reviewUploadPhotoAsync") { (uri: String) throws -> [String: Any] in
      try PhotoUploadReview.review(uri: uri)
    }
    AsyncFunction("renderFirstDisplayAsync") { (ids: [String], background: String, font: String, config: String) throws -> String in
      try FirstDisplayRenderer.render(ids: ids, background: background, font: font, configuration: config)
    }
    AsyncFunction("generatePetTrialAsync") { (base: String, token: String, selection: String) async throws -> [String: String] in
      guard #available(iOS 17.0, *) else { throw PetVersionError() }
      return try await PetTrialRunner.run(base: base, token: token, selection: selection) { message in
        self.sendEvent("onPetTrialProgress", ["message": message])
      }
    }


    AsyncFunction("generateFivePetTrialAsync") { (base: String, token: String, request: String) async throws -> [String: String] in
      guard #available(iOS 17.0, *) else { throw PetVersionError() }
      return try await FivePetTrialRunner.run(base: base, token: token, requestBody: request) { message in
        self.sendEvent("onPetTrialProgress", ["message": message])
      }
    }

    AsyncFunction("isUploadPhotoFileAsync") { (uri: String) -> Bool in
      guard let url = URL(string: uri), url.isFileURL,
            let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
            let type = CGImageSourceGetType(source) else { return false }
      return type as String != "com.compuserve.gif"
    }

    AsyncFunction("prepareDisplayPhotoAsync") { (uri: String, preserveCameraMetadata: Bool) throws -> String in
      guard let url = URL(string: uri), url.isFileURL,
            let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
              kCGImageSourceCreateThumbnailFromImageAlways: true,
              kCGImageSourceCreateThumbnailWithTransform: true,
              kCGImageSourceThumbnailMaxPixelSize: 1600
            ] as CFDictionary) else {
        throw NSError(domain: "LocalPhotoCuration", code: 4, userInfo: [NSLocalizedDescriptionKey: "无法准备首次投屏照片"])
      }
      let output = FileManager.default.temporaryDirectory.appendingPathComponent("echo-first-" + UUID().uuidString + ".jpg")
      if preserveCameraMetadata {
        let original = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] ?? [:]
        var properties: [String: Any] = [kCGImageDestinationLossyCompressionQuality as String: 0.82]
        func copyStrings(_ dictionary: CFString, _ fields: [CFString]) {
          let key = dictionary as String
          guard let values = original[key] as? [String: Any] else { return }
          let allowed = values.filter { field, value in
            fields.contains { $0 as String == field } && value is String
          }
          if !allowed.isEmpty { properties[key] = allowed }
        }
        copyStrings(kCGImagePropertyTIFFDictionary, [kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel])
        copyStrings(kCGImagePropertyExifDictionary, [kCGImagePropertyExifDateTimeOriginal])
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
          throw NSError(domain: "LocalPhotoCuration", code: 4, userInfo: [NSLocalizedDescriptionKey: "无法准备上传照片"])
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
          throw NSError(domain: "LocalPhotoCuration", code: 4, userInfo: [NSLocalizedDescriptionKey: "无法准备上传照片"])
        }
        try (data as Data).write(to: output, options: .atomic)
      } else {
        guard let data = UIImage(cgImage: image).jpegData(compressionQuality: 0.82) else {
          throw NSError(domain: "LocalPhotoCuration", code: 4, userInfo: [NSLocalizedDescriptionKey: "无法准备首次投屏照片"])
        }
        try data.write(to: output, options: .atomic)
      }
      return output.absoluteString
    }

    // Metadata only: no quality score, OCR, semantic labels or duplicate rejection.
    AsyncFunction("filterUploadTypesAsync") { (ids: [String]) -> [String: Any] in
      let fetch = PHAsset.fetchAssets(withLocalIdentifiers: ids.map { Self.normalizedIdentifier($0) }, options: nil)
      var assets: [String: PHAsset] = [:]
      fetch.enumerateObjects { asset, _, _ in assets[asset.localIdentifier] = asset }
      var accepted: [String] = [], reviewed: [String] = []
      for id in ids {
        guard let asset = assets[Self.normalizedIdentifier(id)] else { continue }
        reviewed.append(id)
        let gif = PHAssetResource.assetResources(for: asset).contains {
          $0.uniformTypeIdentifier == "com.compuserve.gif" || $0.originalFilename.lowercased().hasSuffix(".gif")
        }
        if asset.mediaType == .image && !asset.mediaSubtypes.contains(.photoScreenshot) && !gif && !asset.isHidden { accepted.append(id) }
      }
      return ["acceptedIds": accepted, "reviewedIds": reviewed]
    }

    AsyncFunction("observeFileAsync") { (uri: String) throws -> [String: Any] in
      guard let url = URL(string: uri), url.isFileURL,
            let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
        throw NSError(domain: "LocalPhotoCuration", code: 2, userInfo: [NSLocalizedDescriptionKey: "照片原文件不可用"])
      }
      func image(_ size: Int) throws -> CGImage {
        guard let result = CGImageSourceCreateThumbnailAtIndex(source, 0, [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: size
        ] as CFDictionary) else { throw NSError(domain: "LocalPhotoCuration", code: 3) }
        return result
      }
      // Match the confirmed baseline's public Vision revisions and input sizes.
      let classification = VNClassifyImageRequest()
      classification.revision = VNClassifyImageRequestRevision1
      try VNImageRequestHandler(cgImage: image(640), orientation: .up).perform([classification])
      let faces = VNDetectFaceRectanglesRequest()
      faces.revision = VNDetectFaceRectanglesRequestRevision3
      let humans = VNDetectHumanRectanglesRequest()
      humans.revision = VNDetectHumanRectanglesRequestRevision2
      humans.upperBodyOnly = true
      try VNImageRequestHandler(cgImage: image(1600), orientation: .up).perform([faces, humans])
      func region(_ observation: VNDetectedObjectObservation) -> [String: Any] {
        let box = observation.boundingBox
        return ["box": [box.minX, 1-box.maxY, box.maxX, 1-box.minY], "confidence": observation.confidence]
      }
      return ["version": 1,
              "labels": (classification.results ?? []).map { ["identifier": $0.identifier, "confidence": $0.confidence] as [String: Any] },
              "faces": faces.results?.count ?? 0,
              "face_regions": (faces.results ?? []).map { region($0) },
              "humans": (humans.results ?? []).map { region($0) }]
    }

    AsyncFunction("firstDisplayAssetIdsAsync") { () throws -> [String] in
      let permission = PHPhotoLibrary.authorizationStatus(for: .readWrite)
      guard permission == .authorized || permission == .limited else {
        throw NSError(domain: "LocalPhotoCuration", code: 1,
          userInfo: [NSLocalizedDescriptionKey: "需要照片访问权限才能挑选首次画面"])
      }
      let options = PHFetchOptions()
      options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
      let photos = PHAsset.fetchAssets(with: .image, options: options)
      guard photos.count > 0 else { return [] }
      // Metadata-only sampling across the authorized library, not just the latest cat burst.
      let recentCount = min(8, photos.count)
      var indices = Array(0..<recentCount)
      let spreadCount = min(112, photos.count - recentCount)
      if spreadCount > 0 {
        // Interleave strata so even the first analysis batch spans the whole library.
        for batch in 0..<5 {
          for index in stride(from: batch, to: spreadCount, by: 5) {
            let offset = spreadCount == 1 ? 0 : Int((Double(index) * Double(photos.count - recentCount - 1) / Double(spreadCount - 1)).rounded())
            indices.append(recentCount + offset)
          }
        }
      }
      return indices.map { photos.object(at: $0).localIdentifier }
    }

    AsyncFunction("curateAsync") { (assetIDs: [String], options: [String: Double]) throws -> [String: Any] in
      let permission = PHPhotoLibrary.authorizationStatus(for: .readWrite)
      guard permission == .authorized || permission == .limited else {
        throw NSError(domain: "LocalPhotoCuration", code: 1, userInfo: [
          NSLocalizedDescriptionKey: "需要照片访问权限才能在本机分析相册"
        ])
      }

      let minimumScore = options["minimumScore"] ?? 0.52
      let maximumCandidates = max(1, Int(options["maximumCandidates"] ?? 160))
      let textLineLimit = max(1, Int(options["textLineLimit"] ?? 5))
      let fetch = PHAsset.fetchAssets(withLocalIdentifiers: assetIDs, options: nil)
      var assetByID: [String: PHAsset] = [:]
      fetch.enumerateObjects { asset, _, _ in assetByID[asset.localIdentifier] = asset }

      var accepted: [[String: Any]] = []
      var rejected: [String: Int] = [:]
      var unavailable = 0
      var reviewedIDs: [String] = []

      for assetID in assetIDs {
        guard let asset = assetByID[Self.normalizedIdentifier(assetID)] ?? assetByID[assetID] else {
          unavailable += 1
          continue
        }
        if asset.mediaSubtypes.contains(.photoScreenshot) {
          reviewedIDs.append(assetID)
          rejected["screenshot", default: 0] += 1
          continue
        }
        guard let image = Self.thumbnail(for: asset) else {
          unavailable += 1
          continue
        }
        reviewedIDs.append(assetID)

        let signals = Self.analyze(image: image, textLineLimit: textLineLimit)
        if let reason = signals.rejectionReason {
          rejected[reason, default: 0] += 1
          continue
        }

        var score = 0.42
        score += min(0.20, signals.contrast * 0.35)
        score += signals.hasFace ? 0.14 : 0
        score += asset.isFavorite ? 0.12 : 0
        score += min(asset.pixelWidth, asset.pixelHeight) >= 1080 ? 0.07 : 0
        score += asset.location == nil ? 0 : 0.05
        score -= signals.textLines > 0 ? min(0.12, Double(signals.textLines) * 0.025) : 0

        if score >= minimumScore {
          accepted.append([
            "id": assetID,
            "score": min(1, score),
            "hasFace": signals.hasFace,
            "category": options["diverse"] == 1 ? Self.photoCategory(image, hasFace: signals.hasFace) : "other",
            "visualHash": options["diverse"] == 1 ? Self.visualHash(image) : "",
            "burstId": asset.burstIdentifier ?? "",
            "textLines": signals.textLines,
            "favorite": asset.isFavorite,
            "creationTime": asset.creationDate?.timeIntervalSince1970 ?? 0,
          ])
        } else {
          rejected["low_quality", default: 0] += 1
        }
      }

      accepted.sort {
        let left = $0["score"] as? Double ?? 0
        let right = $1["score"] as? Double ?? 0
        if left != right { return left > right }
        return ($0["creationTime"] as? Double ?? 0) > ($1["creationTime"] as? Double ?? 0)
      }
      let candidates = Array(accepted.prefix(maximumCandidates))
      return [
        "version": 1,
        "reviewedIds": reviewedIDs,
        "engine": "apple-vision-local-v1",
        "inspected": assetIDs.count,
        "analyzed": max(0, assetIDs.count - unavailable),
        "unavailable": unavailable,
        "eligible": accepted.count,
        "candidates": candidates,
        "rejected": rejected,
      ]
    }
  }

  private struct Signals {
    let contrast: Double
    let hasFace: Bool
    let textLines: Int
    let rejectionReason: String?
  }

  // Category is visual evidence for batch diversity, never an admission override.
  // Small luminance difference hash: no image bytes leave the device for deduplication.
  private static func visualHash(_ image: CGImage) -> String {
    var pixels = [UInt8](repeating: 0, count: 9 * 8)
    let rendered = pixels.withUnsafeMutableBytes { buffer -> Bool in
      guard let context = CGContext(data: buffer.baseAddress, width: 9, height: 8,
        bitsPerComponent: 8, bytesPerRow: 9, space: CGColorSpaceCreateDeviceGray(),
        bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
      context.interpolationQuality = .medium
      context.draw(image, in: CGRect(x: 0, y: 0, width: 9, height: 8))
      return true
    }
    guard rendered else { return "" }
    return (0..<64).map { index in
      let offset = (index / 8) * 9 + index % 8
      return pixels[offset] > pixels[offset + 1] ? "1" : "0"
    }.joined()
  }

  private static func photoCategory(_ image: CGImage, hasFace: Bool) -> String {
    let request = VNClassifyImageRequest()
    request.revision = VNClassifyImageRequestRevision1
    guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return hasFace ? "people" : "other" }
    let labels = (request.results ?? []).prefix(5).filter { $0.confidence >= 0.25 }.map { $0.identifier.lowercased() }
    let groups: [(String, [String])] = [
      ("animals", ["animal", "cat", "dog", "bird", "pet"]),
      ("food", ["food", "meal", "fruit", "dessert", "drink"]),
      ("nature", ["landscape", "mountain", "beach", "sky", "flower", "plant", "forest"]),
      ("places", ["building", "architecture", "street", "city"])
    ]
    if hasFace { return "people" }
    for (category, words) in groups where labels.contains(where: { label in words.contains(where: { label.contains($0) }) }) { return category }
    return "other"
  }

  private static func normalizedIdentifier(_ value: String) -> String {
    if value.hasPrefix("ph://") { return String(value.dropFirst(5)) }
    return value
  }

  private static func thumbnail(for asset: PHAsset) -> CGImage? {
    let options = PHImageRequestOptions()
    options.isSynchronous = true
    options.isNetworkAccessAllowed = false
    options.deliveryMode = .highQualityFormat
    options.resizeMode = .fast
    var output: CGImage?
    PHImageManager.default().requestImage(
      for: asset,
      targetSize: CGSize(width: 384, height: 384),
      contentMode: .aspectFit,
      options: options
    ) { image, _ in output = image?.cgImage }
    return output
  }

  private static func analyze(image: CGImage, textLineLimit: Int) -> Signals {
    let faceRequest = VNDetectFaceRectanglesRequest()
    let textRequest = VNRecognizeTextRequest()
    textRequest.recognitionLevel = .fast
    textRequest.usesLanguageCorrection = false
    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    try? handler.perform([faceRequest, textRequest])
    let textLines = textRequest.results?.filter { $0.confidence >= 0.45 }.count ?? 0
    let stats = luminanceStats(image: image)

    let rejection: String?
    if textLines >= textLineLimit { rejection = "text_heavy" }
    else if stats.mean < 0.08 { rejection = "too_dark" }
    else if stats.mean > 0.94 { rejection = "overexposed" }
    else if stats.contrast < 0.035 { rejection = "low_contrast" }
    else { rejection = nil }

    return Signals(
      contrast: stats.contrast,
      hasFace: !(faceRequest.results?.isEmpty ?? true),
      textLines: textLines,
      rejectionReason: rejection
    )
  }

  private static func luminanceStats(image: CGImage) -> (mean: Double, contrast: Double) {
    let width = 32, height = 32
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    guard let context = CGContext(
      data: &pixels,
      width: width,
      height: height,
      bitsPerComponent: 8,
      bytesPerRow: width * 4,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return (0.5, 0) }
    context.interpolationQuality = .low
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

    var values: [Double] = []
    values.reserveCapacity(width * height)
    for offset in stride(from: 0, to: pixels.count, by: 4) {
      let value = (0.2126 * Double(pixels[offset]) + 0.7152 * Double(pixels[offset + 1]) + 0.0722 * Double(pixels[offset + 2])) / 255
      values.append(value)
    }
    let mean = values.reduce(0, +) / Double(values.count)
    let variance = values.reduce(0) { $0 + pow($1 - mean, 2) } / Double(values.count)
    return (mean, sqrt(variance))
  }
}

private struct DailyTemplateVersionError: LocalizedError { var errorDescription: String? { "此主题需要 iOS 17 或以上系统" } }
private struct PetVersionError: LocalizedError { var errorDescription: String? { "宠物拼贴需要 iOS 17 或以上系统" } }
