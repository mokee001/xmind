import Foundation

@available(iOS 17, macOS 14, *)
enum GoTemplate {
  // The task owns its input files. Only the selected ID and aggregate counts
  // leave this renderer. Never serialize landmarks, OCR text or face crops.
  static func render(photos: [DailyAlbumPhoto], assets: [String: Data],
                     progress: @escaping @Sendable (String) -> Void) throws -> DailyAlbumResult {
    try Task.checkCancellation()
    guard let config = assets["selection.json"] else { throw GoError.invalid }
    let layout = try GoLayout(assets: assets)
    let pool = try GoSelection.select(photos, config: config) { done, total in
      progress("正在分析人像（\(done)/\(total)）…")
    }
    let eligiblePhotos = Set(pool.map(\.id)).count
    func result(_ png: Data, chosen: String?, attempts: Int) throws -> DailyAlbumResult {
      let ids = chosen.map { [$0] } ?? []
      let report: [String: Any] = [
        "status": chosen == nil ? "decoration_only" : (attempts == 1 ? "standard" : "replacement"),
        "candidateCount": photos.count, "qualifiedPhotos": eligiblePhotos, "qualifiedFaces": pool.count,
        "attempts": attempts, "rejected": attempts - ids.count, "pending": 0,
        "selectedCount": ids.count, "slots": ids.isEmpty ? [] : [1]
      ]
      return DailyAlbumResult(png: png, ids: ids,
                              report: try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]))
    }
    for (index, candidate) in pool.enumerated() {
      try Task.checkCancellation()
      progress("正在提取头像并合成画面…")
      do {
        let png = try autoreleasepool {
          let image = try GoSelection.segment(candidate)
          try Task.checkCancellation()
          return try layout.render(image, candidate).png
        }
        return try result(png, chosen: candidate.id, attempts: index + 1)
      } catch GoError.reject {
        // Only a conclusive, candidate-specific rejection allows a replacement.
        continue
      }
    }
    try Task.checkCancellation()
    return try result(layout.decoration(), chosen: nil, attempts: pool.count)
  }
}
