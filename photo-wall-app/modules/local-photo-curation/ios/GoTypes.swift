import Foundation

// Unassociated sRGB, top-left row first. Vision landmarks use the same
// orientation and are normalized relative to the complete, upright image.
struct GoRaster {
  let width: Int
  let height: Int
  var rgba: [UInt8]
}

struct GoCandidate {
  let id: String
  let url: URL
  let index: Int
  let face: [Double]
  let otherFaces: [[Double]]
  let lm: [String: [[Double]]]
  let clarity: Double
  let score: Double
}

struct GoHeadResult {
  let cut: GoRaster
  let skin: [UInt8]
  let box: [Int]
}

enum GoError: Error {
  case reject(String)
  case pending
  case invalid
}
