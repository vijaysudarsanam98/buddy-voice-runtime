import FoundationModels

@MainActor enum Local {
    private static var warmed: LanguageModelSession?
    private static func fresh() -> LanguageModelSession {
        LanguageModelSession(instructions:"Answer directly in the user's language. Use one short sentence, ideally under 15 words. Omit greetings and restating the question. Never assert personal facts or current live information. If uncertain say you don't know.")
    }
    static func prime() {
        guard warmed == nil, SystemLanguageModel.default.availability == .available else { return }
        let session = fresh()
        session.prewarm()
        warmed = session
    }
    static func generate(_ prompt: String, locale: String, preview: (String) -> Void) async throws -> String? {
        guard SystemLanguageModel.default.availability == .available else { return nil }
        let session = warmed ?? fresh()
        warmed = nil
        let stream = session.streamResponse(to: String(prompt.prefix(1200)), options: GenerationOptions(sampling: .greedy, maximumResponseTokens: 64))
        var answer = ""
        var nextUpdate = 0.0
        for try await snapshot in stream {
            try Task.checkCancellation()
            answer = snapshot.content
            let now = ProcessInfo.processInfo.systemUptime
            if now >= nextUpdate && !answer.isEmpty {
                preview(answer)
                nextUpdate = now + 0.08
            }
        }
        return answer.isEmpty ? nil : answer
    }
}

import Vision
import ImageIO

enum OpticalVision {
  static func transcription(_ pages: [Data]) async -> LensDraft {
    await Task.detached(priority: .userInitiated) {
      LensDraft.extract(pages.map { bytes in
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        do { try VNImageRequestHandler(data: bytes).perform([request]) }
        catch { return [] }
        var groups = [[VNRecognizedTextObservation]]()
        for detection in (request.results ?? []).sorted(by: { $0.boundingBox.midY > $1.boundingBox.midY }) {
          if let previous = groups.last?.first?.boundingBox,
            abs(previous.midY - detection.boundingBox.midY) < min(previous.height, detection.boundingBox.height) * 0.55 {
            groups[groups.count - 1].append(detection)
          } else { groups.append([detection]) }
        }
        return groups.map { group in
          group.sorted { $0.boundingBox.minX < $1.boundingBox.minX }.map { box in
            guard let value = box.topCandidates(1).first, value.confidence >= 0.8 else { return "?" }
            return value.string
          }.joined(separator: " ")
        }
      })
    }.value
  }

  static func scene(_ url: URL) async -> SceneEvidence? {
    await Task.detached(priority: .utility) {
      guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
        let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: 1024] as CFDictionary) else { return nil }
      let request = VNClassifyImageRequest()
      let text = VNDetectTextRectanglesRequest()
      do { try VNImageRequestHandler(cgImage: image).perform([request, text]) }
      catch { return nil }
      var pixels = [UInt8](repeating: 0, count: 64 * 64)
      let good = pixels.withUnsafeMutableBytes { buffer -> Bool in
        guard let context = CGContext(data: buffer.baseAddress, width: 64, height: 64, bitsPerComponent: 8,
          bytesPerRow: 64, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 64))
        return true
      }
      guard good else { return nil }
      let labels = (request.results ?? []).filter { $0.confidence >= 0.55 }.prefix(6).map { $0.identifier }
      let similarities = try? SceneMatcher.shared?.scores(image)
      return SceneEvidence(labels: labels, textRegions: text.results?.count ?? 0,
        dark: pixels.filter { $0 < 35 }.count * 100 / pixels.count,
        bright: pixels.filter { $0 > 245 }.count * 100 / pixels.count, clip: SceneEvidence.match(similarities ?? []))
    }.value
  }
}

import CoreML

/// Closed vocabulary CLIP. Only the image encoder and normalized public prompt vectors ship.
final class SceneMatcher {
  static let shared = Bundle.main.resourceURL.flatMap { try? SceneMatcher($0.appendingPathComponent("OpticalModels")) }
  private let encoder: MLModel
  private let vectors: [String: [Float]]
  private let lock = NSLock()
  init(_ folder: URL) throws {
    let data = try Data(contentsOf: folder.appendingPathComponent("prompts.json"))
    vectors = try JSONDecoder().decode([String: [Float]].self, from: data)
    guard vectors.count == 14, vectors.values.allSatisfy({ $0.count == 512 }) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    encoder = try MLModel(contentsOf: folder.appendingPathComponent("clip-image.mlmodelc"))
  }

  func scores(_ image: CGImage) throws -> [(String,Float)] {
    lock.lock()
    defer { lock.unlock() }
    let side = 224, count = side * side
    var pixels = [UInt8](repeating: 0, count: 4 * count)
    try pixels.withUnsafeMutableBytes { buffer in
      guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
        bytesPerRow: 4 * side, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
      else { throw CocoaError(.fileReadCorruptFile) }
      let scale = CGFloat(side) / CGFloat(min(image.width, image.height))
      let w = CGFloat(image.width) * scale, h = CGFloat(image.height) * scale
      context.interpolationQuality = .high
      context.draw(image, in: CGRect(x: (224-w)/2, y: (224-h)/2, width: w, height: h))
    }
    let input = try MLMultiArray(shape: [1,3,224,224], dataType: .float32)
    let mean: [Float] = [0.48145466, 0.4578275, 0.40821073]
    let std: [Float] = [0.26862954, 0.26130258, 0.27577711]
    input.withUnsafeMutableBufferPointer(ofType: Float.self) { values, strides in
      for c in 0..<3 {
        for i in 0..<count {
          values[c*strides[1] + (i/side)*strides[2] + (i%side)*strides[3]] =
            (Float(pixels[4*i+c])/255 - mean[c]) / std[c]
        }
      }
    }
    let features = try MLDictionaryFeatureProvider(dictionary:["image":input])
    guard let result = try encoder.prediction(from:features).featureValue(for:"embedding")?.multiArrayValue,
      result.count == 512 else { throw CocoaError(.fileReadCorruptFile) }
    let vector = (0..<512).map { result[$0].floatValue }
    let length = sqrt(vector.reduce(Float.zero) { $0 + $1 * $1 })
    guard length.isFinite, length > 0 else { throw CocoaError(.fileReadCorruptFile) }
    return vectors.map { name, prompt in
      var dot: Float = 0
      for i in 0..<512 { dot += prompt[i] * vector[i] }
      return (name, dot / length)
    }.sorted { $0.1 > $1.1 }
  }
}
