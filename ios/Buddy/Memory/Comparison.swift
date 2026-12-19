import Foundation

enum Clarity: String, Codable, CaseIterable {
  case clear = "Clear"
  case blurry = "Blurry"
  case unsure = "Unsure"
  case clearer = "Clearer"
  case same = "Same"
  case worse = "Less clear"
  static func parse(_ raw: String) -> Self? {
    let text = raw.lowercased().trimmingCharacters(
      in: .punctuationCharacters.union(.whitespacesAndNewlines))
    switch text {
    case "clear", "it is clear", "it's clear", "clear now", "साफ है", "साफ़ है": return .clear
    case "not clear", "unclear", "blurry", "it is blurry", "blurred", "धुंधला", "धुंधला है": return .blurry
    case "clearer", "more clear", "this is clearer", "it is clearer", "better", "second",
      "second one", "दूसरा", "बेहतर":
      return .clearer
    case "same", "the same", "no change", "दोनों": return .same
    case "worse", "less clear", "first", "first one", "पहला": return .worse
    case "unsure", "not sure", "skip": return .unsure
    default: return nil
    }
  }
}

struct ViewingSample: Codable {
  let cm: Int?
  let rating: Clarity
  var label: String {
    let distance = cm.map { "≈\($0) cm from camera" } ?? "Distance unknown"
    return "\(distance) · \(rating.rawValue)"
  }

  var source: String? = nil
}

// Only accept a tight group of points near the optical axis across several distinct frames.
struct TargetDistance {
  private var recent: [Float] = []
  mutating func update(points: [SIMD3<Float>], plane: Float? = nil, estimatedPlane: Float? = nil) -> Int? {
    var depths: [Float] = []
    for point in points {
      let depth = -point.z
      guard (0.12...6).contains(depth),
        hypot(point.x, point.y) < depth * 0.075
      else { continue }
      depths.append(depth)
    }
    depths.sort()
    // Reject a background plane if local features indicate a different surface.
    func agrees(_ candidate: Float) -> Bool {
      guard candidate.isFinite, (0.12...6).contains(candidate) else { return false }
      let matching = depths.filter { abs($0 - candidate) <= max(0.025, candidate * 0.08) }
      return matching.count * 5 >= depths.count * 4
    }
    let median: Float
    if depths.count >= 5, agrees(depths[depths.count / 2]) {
      median = depths[depths.count / 2]
    } else if let plane, agrees(plane) {
      median = plane
    } else if let estimatedPlane, depths.count >= 2, agrees(estimatedPlane) {
      median = estimatedPlane
    } else {
      recent.removeAll()
      return nil
    }
    recent.append(median)
    if recent.count > 5 { recent.removeFirst() }
    guard recent.count == 5, let low = recent.min(), let high = recent.max(),
      high - low <= max(0.015, median * 0.04)
    else { return nil }
    return Int((recent.sorted()[2] * 100).rounded())
  }
}

struct Comparison: Codable {
  let first: ViewingSample
  let second: ViewingSample
  var summary: String {
    "Photo 1 · " + first.label + "\nPhoto 2 · " + second.label
  }
}

enum RecordingWords {
  static func stop(_ text: String) -> Bool {
    text.range(
      of: #"(?i)(?:^|\s)(?:stop(?: recording)?|बंद करो|रुको|स्टॉप)[.!?।\s]*$"#, options: .regularExpression
    ) != nil
  }
  static func note(_ text: String) -> String {
    text.replacingOccurrences(
      of: #"(?i)(?:^|\s)(?:stop(?: recording)?|बंद करो|रुको|स्टॉप)[.!?।\s]*$"#, with: "",
      options: .regularExpression)
  }
}
