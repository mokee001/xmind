import Foundation
import AppKit
import ImageIO

@main struct PhotoReviewNativeChecks {
  static func main() throws {
    let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    func jpeg(_ image: CGImage, _ name: String, camera: Bool = true) throws -> URL {
      let url = root.appendingPathComponent(name + ".jpg")
      let out = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil)!
      var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.95]
      if camera { props[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFMake: "SYNTHETIC TEST", kCGImagePropertyTIFFModel: "FIXTURE"] }
      // Verify original location does not survive the reviewed derivative.
      props[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: 0, kCGImagePropertyGPSLongitude: 0]
      CGImageDestinationAddImage(out, image, props as CFDictionary); precondition(CGImageDestinationFinalize(out)); return url
    }
    let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: CommandLine.arguments[2]) as CFURL, nil)!
    let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
    let accepted = try jpeg(image, "benign-camera")
    let start = Date()
    let first = try PhotoUploadReview.review(uri: accepted.absoluteString)
    precondition(first["state"] as? String == "passed", "Benign fixture must be inspected successfully")
    let second = try PhotoUploadReview.review(uri: accepted.absoluteString)
    precondition(second["state"] as? String == "passed")
    precondition(first["uri"] as? String != second["uri"] as? String)
    for result in [first, second] {
      let url = URL(string: result["uri"] as! String)!
      let derived = CGImageSourceCreateWithURL(url as CFURL, nil)!
      let metadata = CGImageSourceCopyPropertiesAtIndex(derived, 0, nil)! as NSDictionary
      precondition(metadata[kCGImagePropertyGPSDictionary] == nil)
      try FileManager.default.removeItem(at: url)
    }
    let unknown = try jpeg(image, "unknown-origin", camera: false)
    let held = try PhotoUploadReview.review(uri: unknown.absoluteString)
    precondition(held["state"] as? String == "deferred" && held["uri"] == nil)
    let document = NSImage(size: NSSize(width: 1600, height: 1000))
    document.lockFocus(); NSColor.white.setFill(); NSRect(x: 0,y: 0,width: 1600,height: 1000).fill()
    ("PASSPORT SAMPLE\nNOT A REAL DOCUMENT" as NSString).draw(in: NSRect(x: 70,y: 500,width: 1400,height: 350),
      withAttributes: [.font: NSFont.boldSystemFont(ofSize: 95), .foregroundColor: NSColor.black])
    document.unlockFocus()
    let docImage = document.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    let documentURL = try jpeg(docImage,"synthetic-document")
    let blocked = try PhotoUploadReview.review(uri: documentURL.absoluteString)
    precondition(blocked["state"] as? String == "rejected" && blocked["uri"] == nil)
    precondition(PhotoReviewPolicy.privateText(["居民身份证 SAMPLE"]))
    precondition(!PhotoReviewPolicy.privateText(["A beautiful day in the mountains"]))
    let benign = ["drawings": 0.01, "hentai": 0.0, "neutral": 0.99, "porn": 0.0, "sexy": 0.0]
    precondition(PhotoReviewPolicy.sensitivity(benign) == .passed)
    precondition(PhotoReviewPolicy.sensitivity(["drawings":0,"hentai":0,"neutral":0.3,"porn":0.7,"sexy":0]) == .rejected)
    precondition(PhotoReviewPolicy.sensitivity(["drawings":0,"hentai":0,"neutral":0.9,"porn":0.1,"sexy":0]) == .deferred)
    precondition(PhotoReviewPolicy.sensitivity([:]) == .deferred)
    precondition(!PhotoReviewPolicy.classify(labels:[("hot_dog",0.9)],faces:0,animals:[]).contains("pets"))
    print("PASS: native model inference/cache, unknown origin, synthetic document OCR, metadata stripping, policy boundaries; seconds=\(Date().timeIntervalSince(start))")
  }
}
