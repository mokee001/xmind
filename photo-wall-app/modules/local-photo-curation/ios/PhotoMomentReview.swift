import CoreImage
import Foundation
import Photos
import UIKit

/// Only the hash lookup touches the authorized library. Decoding and Vision
/// are restricted to the caller's current batch of approved source hashes.
enum PhotoMomentReview {
  static let queue = DispatchQueue(label: "photo-wall.local-moments", qos: .utility)

  private static var canRead: Bool {
    let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    MomentAssetIndex.shared.updateAccess(status)
    return status == .authorized || status == .limited
  }

  private static func sources(_ keys: [String]) -> [(key: String, asset: PHAsset, version: Double)] {
    dispatchPrecondition(condition: .onQueue(queue))
    guard canRead, !keys.isEmpty else { return [] }
    let requested = MomentAssetIndex.shared.resolve(keys)
    guard !requested.isEmpty else { return [] }
    // Never use a cached PHAsset: limited-library grants and edits can change.
    let fetched = PHAsset.fetchAssets(withLocalIdentifiers: requested.map(\.id), options: nil)
    var assets = [String: PHAsset]()
    fetched.enumerateObjects { asset, _, _ in assets[asset.localIdentifier] = asset }
    return requested.compactMap { key, id in
      guard let asset = assets[id], asset.mediaType == .image, !asset.isHidden,
            !asset.mediaSubtypes.contains(.photoScreenshot) else { return nil }
      // Match expo-media-library exportDate and the uploaded sourceVersion.
      let version = (asset.modificationDate?.timeIntervalSince1970 ?? 0) * 1000
      let taken = (asset.creationDate?.timeIntervalSince1970 ?? 0) * 1000
      return (key, asset, version != 0 ? version : taken)
    }
  }

  static func visible(_ keys: [String]) -> [[String: Any]] {
    let results: [[String: Any]] = sources(keys).map { ["key": $0.key, "version": $0.version] }
    return canRead ? results : []
  }

  static func stateDirectory() throws -> String {
    let manager = FileManager.default
    let root = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    var path = root.appendingPathComponent("EchoPeople", isDirectory: true)
    let attrs: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
    try manager.createDirectory(at: path, withIntermediateDirectories: true, attributes: attrs)
    try manager.setAttributes(attrs, ofItemAtPath: path.path)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try path.setResourceValues(values)
    let uri = path.absoluteString
    return uri.hasSuffix("/") ? uri : uri + "/"
  }

  static func portrait(key: String, version: Double, box: [Double]) -> String? {
    autoreleasepool {
      guard version.isFinite, version >= 0, let current = sources([key]).first,
            abs(current.version - version) < 1 else { return nil }
      let context = CIContext(options: [.cacheIntermediates: false])
      guard let image = thumbnail(current.asset, context: context, maximum: 1600),
            let bytes = MomentVision.portraitJPEG(image, box: box),
            let latest = sources([key]).first, latest.version == current.version else { return nil }
      return "data:image/jpeg;base64," + bytes.base64EncodedString()
    }
  }

  static func review(_ keys: [String]) -> [[String: Any]] {
    guard keys.count <= 12 else { return [] }
    let requested = sources(keys)
    guard !requested.isEmpty else { return [] }
    let context = CIContext(options: [.cacheIntermediates: false])
    var results = [[String: Any]]()
    for (key, asset, version) in requested {
      guard canRead else { return [] }
      autoreleasepool {
        guard let image = thumbnail(asset, context: context),
              let hints = try? MomentVision.analyze(image) else { return }
        let taken = (asset.creationDate?.timeIntervalSince1970 ?? 0) * 1000
        var row: [String: Any] = [
          "key": key, "version": version, "taken": taken,
          "flags": hints.flags, "faces": hints.faces
        ]
        if let location = asset.location, location.horizontalAccuracy >= 0,
           CLLocationCoordinate2DIsValid(location.coordinate) {
          row["lat"] = MomentVision.coarse(location.coordinate.latitude)
          row["lon"] = MomentVision.coarse(location.coordinate.longitude)
        }
        results.append(row)
      }
    }
    return canRead ? results : []
  }

  private static func thumbnail(_ asset: PHAsset, context: CIContext, maximum: CGFloat = 1280) -> CGImage? {
    let options = PHImageRequestOptions()
    options.isSynchronous = true // Dedicated serial utility queue, one thumbnail in memory.
    options.isNetworkAccessAllowed = false
    options.deliveryMode = .highQualityFormat
    options.resizeMode = .exact
    options.version = .current
    var result: CGImage?
    PHImageManager.default().requestImage(
      for: asset, targetSize: CGSize(width: maximum, height: maximum),
      contentMode: .aspectFit, options: options
    ) { image, info in
      guard info?[PHImageErrorKey] == nil, info?[PHImageCancelledKey] as? Bool != true,
            info?[PHImageResultIsDegradedKey] as? Bool != true,
            let image, let raw = image.cgImage else { return }
      let orientation: CGImagePropertyOrientation
      switch image.imageOrientation {
      case .up: result = raw; return
      case .down: orientation = .down
      case .left: orientation = .left
      case .right: orientation = .right
      case .upMirrored: orientation = .upMirrored
      case .downMirrored: orientation = .downMirrored
      case .leftMirrored: orientation = .leftMirrored
      case .rightMirrored: orientation = .rightMirrored
      @unknown default: return
      }
      let upright = CIImage(cgImage: raw).oriented(orientation)
      result = context.createCGImage(upright, from: upright.extent)
    }
    return result
  }
}

/// Access is serialized by PhotoMomentReview.queue. Keep only an in-memory
/// lookup and the PhotoKit change cursor, not thumbnails, coordinates or prints.
private final class MomentAssetIndex: NSObject, PHPhotoLibraryChangeObserver, @unchecked Sendable {
  static let shared = MomentAssetIndex()
  private var cursor: PHFetchResult<PHAsset>?
  private var ids = [String: String]()
  private var access: PHAuthorizationStatus?
  private var observing = false

  func updateAccess(_ status: PHAuthorizationStatus) {
    guard access != status else { return }
    access = status
    cursor = nil
    ids.removeAll()
    let allowed = status == .authorized || status == .limited
    if allowed && !observing { PHPhotoLibrary.shared().register(self) }
    if !allowed && observing { PHPhotoLibrary.shared().unregisterChangeObserver(self) }
    observing = allowed
  }

  func resolve(_ keys: [String]) -> [(key: String, id: String)] {
    if cursor == nil {
      let photos = PHAsset.fetchAssets(with: .image, options: nil)
      ids.reserveCapacity(photos.count)
      photos.enumerateObjects { asset, _, _ in
        let id = asset.localIdentifier
        self.ids[MomentVision.sourceKey(id)] = id
      }
      cursor = photos
    }
    return keys.compactMap { key in ids[key].map { (key, $0) } }
  }

  func photoLibraryDidChange(_ change: PHChange) {
    PhotoMomentReview.queue.async {
      guard let cursor = self.cursor, let details = change.changeDetails(for: cursor) else { return }
      guard details.hasIncrementalChanges else {
        self.cursor = nil
        self.ids.removeAll()
        return
      }
      for asset in details.removedObjects { self.ids[MomentVision.sourceKey(asset.localIdentifier)] = nil }
      for asset in details.insertedObjects {
        self.ids[MomentVision.sourceKey(asset.localIdentifier)] = asset.localIdentifier
      }
      self.cursor = details.fetchResultAfterChanges
    }
  }
}
