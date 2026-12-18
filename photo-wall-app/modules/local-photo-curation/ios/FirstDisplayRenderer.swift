import Foundation
import UIKit
import Photos
import ImageIO
import CoreText

enum FirstDisplayRenderer {
  static func render(ids: [String], background: String, font: String, configuration: String) throws -> String {
    let access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    guard access == .authorized || access == .limited, ids.count == 8, Set(ids).count == 8 else { throw fail("需要八张已授权的合格照片") }
    guard let bgURL = URL(string: background), bgURL.isFileURL, let bg = UIImage(contentsOfFile: bgURL.path),
          let data = configuration.data(using: .utf8), let config = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let slots = config["slots"] as? [[String: Any]], slots.count == 8 else { throw fail("首次投屏模板不可用") }
    if let fontURL = URL(string: font), fontURL.isFileURL { CTFontManagerRegisterFontsForURL(fontURL as CFURL, .process, nil) }
    var signatureFont: UIFont?
    if let fontURL = URL(string: font), let descriptors = CTFontManagerCreateFontDescriptorsFromURL(fontURL as CFURL) as? [CTFontDescriptor], let descriptor = descriptors.first,
       let name = CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String { signatureFont = UIFont(name: name, size: 64) }
    var photos: [UIImage] = []
    for id in ids {
      if let url = URL(string: id), url.isFileURL {
        guard let selected = UIImage(contentsOfFile: url.path) else { throw fail("部分照片尚未下载到手机，请稍后重试") }
        photos.append(selected); continue
      }
      // The caller supplies only the immutable, reviewed derivatives. Never
      // fetch the mutable PhotoKit source again after its review completed.
      throw fail("照片授权范围已变化，请重新准备")
    }
    let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
    let result = UIGraphicsImageRenderer(size: CGSize(width: 2000, height: 2668), format: format).image { context in
      bg.draw(in: CGRect(x: 0, y: 0, width: 2000, height: 2668))
      for (index, slot) in slots.enumerated() {
        guard let f = slot["frame"] as? [String: Double] else { continue }
        let box = CGRect(x: f["x"] ?? 0, y: f["y"] ?? 0, width: f["width"] ?? 1, height: f["height"] ?? 1)
        let image = photos[index]; let scale = max(box.width/image.size.width, box.height/image.size.height)
        let size = CGSize(width: image.size.width*scale, height: image.size.height*scale)
        context.cgContext.saveGState(); context.cgContext.clip(to: box)
        image.draw(in: CGRect(x: box.midX-size.width/2, y: box.midY-size.height/2, width: size.width, height: size.height)); context.cgContext.restoreGState()
      }
      let copy = config["default_copy"] as? [String: String] ?? [:]
      let keys = ["sentence_line_1":"line_1", "sentence_line_2":"line_2", "sentence_line_3":"line_3", "theme_or_mood_tag":"tag"]
      for slot in config["text_slots"] as? [[String: Any]] ?? [] {
        guard let role = slot["role"] as? String, let f = slot["frame"] as? [String: Double] else { continue }
        let signature = role == "user_nickname_signature"
        let text = signature ? "MePlog" : copy[keys[role] ?? ""] ?? ""
        let box = CGRect(x: f["x"] ?? 0, y: f["y"] ?? 0, width: f["width"] ?? 1, height: f["height"] ?? 70)
        var chosen = signature ? signatureFont ?? UIFont.systemFont(ofSize: 64) : UIFont.boldSystemFont(ofSize: 44)
        while (text as NSString).size(withAttributes: [.font:chosen]).width > box.width && chosen.pointSize > 28 { chosen = chosen.withSize(chosen.pointSize-2) }
        let paragraph = NSMutableParagraphStyle(); paragraph.alignment = signature ? .center : .left
        (text as NSString).draw(in: box, withAttributes: [.font:chosen, .foregroundColor: signature ? UIColor.white.withAlphaComponent(0.8) : UIColor(red:196/255,green:206/255,blue:209/255,alpha:1), .paragraphStyle:paragraph])
      }
    }
    guard let jpeg = result.jpegData(compressionQuality: 0.9) else { throw fail("首次画面生成失败") }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("first-wall-"+UUID().uuidString+".jpg")
    try jpeg.write(to:url,options:.atomic); return url.absoluteString
  }
  static func fail(_ text: String) -> NSError { NSError(domain:"FirstDisplay",code:1,userInfo:[NSLocalizedDescriptionKey:text]) }
}
