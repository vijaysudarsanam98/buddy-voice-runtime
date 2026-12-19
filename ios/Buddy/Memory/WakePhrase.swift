import Foundation

enum WakePhrase {
  // nil means no wake phrase. Empty means the wearer paused after the greeting.
  private static let regex = try! NSRegularExpression(
    pattern:
      #"(?i)(?<![\p{L}\p{M}\d])(?:hey|ஹே|ஹாய்|हे|हेय)[\s,।.!?]+(?:buddy|பட்டி|படி|படீ|बडी|बड्डी|बडी़|बडीजी|बड़ी|बड्डि)(?![\p{L}\p{M}\d])"#)

  static func command(in text: String) -> String? {
    let full = NSRange(text.startIndex..., in: text)
    guard let match = regex.matches(in: text, range: full).last,
      let range = Range(match.range, in: text)
    else { return nil }
    return String(text[range.upperBound...]).trimmingCharacters(
      in: .whitespacesAndNewlines.union(.punctuationCharacters))
  }
}

struct WakeTurn {
  private(set) var activated = false

  mutating func receive(_ transcript: String) -> String? {
    if let command = WakePhrase.command(in: transcript) {
      activated = true
      return command
    }
    guard activated else { return nil }
    return transcript.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

enum VisionConcern {
  static func matches(_ input: String) -> Bool {
    let text = input.lowercased().replacingOccurrences(of: "’", with: "'")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let exclusions = [
      "did i ", "do i ", "why ", "what ", "when ", "how ", "have i ",
      "i don't have", "no problem", "no difficulty", "no issues", "never had", "isn't blurry",
    ]
    if exclusions.contains(where: text.hasPrefix) || text.hasSuffix("?") { return false }
    let phrases = [
      "blurry", "blurred", "blurry vision", "looks fuzzy", "looks hazy", "not clear", "too small",
      "can't see", "cannot see", "can't read", "cannot read", "unable to see", "unable to read",
      "trouble seeing", "trouble focusing", "difficulty seeing", "difficulty in reading",
      "difficulty in seeing", "hard to see", "hard to focus", "straining my eyes",
      "eyes hurt", "eye strain", "eyes feel", "my glasses are uncomfortable", "problem reading",
      "dhundhla", "dhundla", "dikh nahi", "nahi dikh", "nahi padh", "धुंधला", "धुँधला",
      "नहीं दिख", "दिख नहीं", "पढ़ नहीं", "पढ़ने में दिक्कत",
    ]
    return phrases.contains(where: text.contains)
  }
}

enum SpeechPause {
  // This timer only ends microphone input. Execution still requires a final transcript.
  static func milliseconds(_ text: String, wake: Bool) -> Int {
    let words = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    if wake && words.isEmpty { return 450 }
    guard !words.isEmpty, words.count <= 80 else { return 1700 }
    switch ReportIntent.parse(words) {
    case .start, .photo: return 600
    case .end, .undo: return 1000
    case .blocked: return 1700
    case .note: break
    }
    if words.range(of: #"(?i)^(?:what is )?-?\d{1,3}\s*(?:plus|minus|times|[+*/-])\s*-?\d{1,3}$"#, options: .regularExpression) != nil {
      return 850
    }
    if words.range(of: #"(?i)^(?:what is the |what['’]s the )?weather in (delhi|pune|chennai)$"#, options: .regularExpression) != nil {
      return 850
    }
    var observation = OpticalReview.Observation(number: 1, cm: nil)
    observation.record(words)
    if observation.rating != nil { return 700 }
    if words.range(of: #"(?i)^(what is my name|where do i live|where did i live before|what is my favou?rite colou?r|show my last report|என் பெயர் என்ன|என் ஊர் என்ன|मेरा नाम क्या है|mera naam kya hai)$"#, options: .regularExpression) != nil {
      return 650
    }
    return 1700
  }
}

// Credit quiet time already spent waiting for a partial speech result.
// Decisions only stop capture. Never dispatch a partial transcript.
struct VoiceEndpoint {
  let targetMS: Int
  let fallbackMS: Int

  init(_ text: String, wake: Bool) {
    let original = SpeechPause.milliseconds(text, wake: wake)
    fallbackMS = original
    if original == 1000 { targetMS = 1000 } // Preserve undo and end-report pauses.
    else if original <= 850 { targetMS = original <= 650 ? 380 : 520 }
    else {
      let words = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
      let question = ["what ", "who ", "where ", "when ", "how ", "why ", "explain ", "tell me "].contains(where: words.hasPrefix)
      let incomplete = [" the"," a"," in"," at"," and"," or"," times"," plus"," minus"," is"," my"," to"," of"," when"].contains(where: words.hasSuffix)
      targetMS = question && !incomplete && words.split(separator:" ").count >= 3 && !Brain.containsCredential(text) ? 720 : 1450
    }
  }

  func remaining(afterPartialMS: Int, quietMS: Int?) -> Int {
    let fallback = max(0, fallbackMS - afterPartialMS)
    guard let quietMS, quietMS >= 0, quietMS <= afterPartialMS + 1500 else { return fallback }
    return min(fallback, max(0, 140 - afterPartialMS, targetMS - quietMS))
  }
}
