import Foundation

struct ReportMoment: Codable, Identifiable {
  let id: UUID
  let date: Date
  private(set) var words: String?
  private(set) var corrected: Bool? = nil
  let cm: Int?
  var isPhoto: Bool { words == nil }

  init(words: String? = nil, cm: Int? = nil) {
    id = UUID()
    date = Date()
    self.words = words
    self.cm = cm
  }

  mutating func correct(_ text: String) -> Bool {
    let replacement = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard words != nil, !replacement.isEmpty, replacement.count <= 500,
      !DiaryStore.sensitive(replacement) else { return false }
    words = replacement
    corrected = true
    return true
  }

  var caption: String {
    if corrected == true, let words { return "Edited note · " + words }
    return words ?? (cm.map { "Photo · approx. \($0) cm from camera" } ?? "Photo · distance unknown")
  }
}

enum ReportIntent: Equatable {
  case start, end, photo, undo, blocked
  case note(String)

  static func splitTurn(_ input: String) -> (note: String?, action: Self) {
    let intent = parse(input)
    guard case .note(let text) = intent,
      let suffix = text.range(of: #"(?i)\s+(?:and |then )?(?:please )?(?:(?:end|finish|stop) (?:the |my |this )?report|(?:take|capture) (?:a |another |the )?(?:photo|picture|image))[.,!।]*$"#,options:.regularExpression)
    else { return (nil,intent) }
    let note = String(text[..<suffix.lowerBound]).trimmingCharacters(in:.whitespaces.union(.punctuationCharacters))
    if note.range(of:#"(?i)\b(?:don't|don’t|do not|never|shouldn't|won't|can't|cannot|not|to|will|if|say)$"#,options:.regularExpression) != nil { return (nil,intent) }
    let action = String(text[suffix]).lowercased().range(of:#"\b(?:take|capture)\b"#,options:.regularExpression) == nil ? Self.end : .photo
    return (note.isEmpty ? nil : note,action)
  }

  static func parse(_ input: String) -> Self {
    guard !DiaryStore.sensitive(input) else { return .blocked }
    let words = input.trimmingCharacters(in: .whitespacesAndNewlines)
    let text = words.lowercased().replacingOccurrences(of: "’", with: "'")
      .replacingOccurrences(of: #"[,.!?।]+"#, with: " ", options: .regularExpression)
      .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
      .trimmingCharacters(in: .whitespaces)
    switch text {
    case "ரிப்போர் தொடங்கு", "report शुरू करो", "report start பண்ணு", "ரிப்போர்ட் ஸ்டார்ட் பண்ணுங்க", "ரிப்போர்ட் தொடங்கு", "ரிப்போர்ட் ஆரம்பி", "அறிக்கையை தொடங்கு", "அறிக்கையைத் தொடங்கு", "ரிப்போர்ட் ஸ்டார்ட் பண்ணு", "report aarambi", "report start pannu": return .start
    case "photo लो", "photo எடு", "போட்டோ எடுங்க", "படம் எடு", "போட்டோ எடு", "ஒரு போட்டோ எடு", "புகைப்படம் எடு", "இன்னொரு படம் எடு", "இன்னொரு போட்டோ எடு", "photo edu", "padam edu": return .photo
    case "report बंद करो", "report முடி", "ரிப்போர்ட் முடிங்க", "ரிப்போர்ட் முடி", "ரிப்போர்ட்டை முடி", "அறிக்கையை முடி", "ரிப்போர்ட் முடிச்சிடு", "report mudichidu", "report mudi": return .end
    case "கடைசி குறிப்பை நீக்கு", "கடைசி பதிவை நீக்கு": return .undo
    default: break
    }
    let prefix =
      #"^(?:hey buddy |buddy )?(?:can you |could you |would you |let's |i want to |i'd like to )?(?:please )?"#
    func matches(_ pattern: String) -> Bool {
      text.range(
        of: prefix + "(?:" + pattern + ")" + #"(?: please| now| for me)?$"#,
        options: .regularExpression) != nil
    }
    if matches(
      #"(?:start|begin|open|make|create) (?:(?:a|an|my|the|new|vision|eye|visual|optometrist|doctor|consultation) )*report(?: for my (?:doctor|optometrist|ophthalmologist))?|report shuru karo|रिपोर्ट शुरू करो"#
    ) {
      return .start
    }
    if matches(
      #"(?:(?:end|finish|stop|complete|close|finalize) (?:(?:this|the|my|vision|current) )*report|end session|stop|that's all|report band karo|report khatam karo|रिपोर्ट बंद करो|रिपोर्ट खत्म करो)"#
    ) {
      return .end
    }
    if matches(
      #"(?:(?:take|add|capture|snap|click) (?:(?:a|an|the|another|one|more|new|this) )*(?:photo|image|picture)(?: of this| of what i'm looking at)?|capture (?:this|again|what i am looking at|what i'm looking at)|take a pic|capture this image|take a shot|photo|photo lo|photo le lo|फ़?ोटो लो|फोटो ले लो|एक फोटो लो)"#
    ) {
      return .photo
    }
    if matches(#"(?:undo|undo that|remove the last entry|delete the last note)"#) { return .undo }
    return words.isEmpty ? .blocked : .note(words)
  }
}

extension DiaryStore {
  func reportPhoto(_ entry: DiaryEntry, _ moment: ReportMoment) -> URL {
    root.appendingPathComponent(entry.id.uuidString).appendingPathComponent(
      moment.id.uuidString + ".jpg")
  }

  func finishReport(_ moments: [ReportMoment], images: [UUID: Data]) throws -> DiaryEntry {
    let notes = moments.compactMap(\.words)
    guard !moments.isEmpty, !notes.contains(where: DiaryStore.sensitive) else {
      throw DiaryError.invalidNote
    }
    let photos = moments.filter(\.isPhoto)
    let entry = DiaryEntry(
      id: UUID(), date: Date(), activity: Activity.suggest(notes.joined(separator: " ")),
      note: "Consultation report · \(photos.count) photos · \(notes.count) notes", hasVideo: false,
      moments: moments)
    let staging = root.appendingPathComponent(".draft-" + entry.id.uuidString)
    let manager = FileManager.default
    try manager.createDirectory(at: staging, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: staging) }
    for photo in photos {
      guard let bytes = images[photo.id], !bytes.isEmpty else { throw DiaryError.invalidMedia }
      try bytes.write(to: staging.appendingPathComponent(photo.id.uuidString + ".jpg"))
    }
    try JSONEncoder().encode(entry).write(to: staging.appendingPathComponent("entry.json"))
    try manager.moveItem(at: staging, to: root.appendingPathComponent(entry.id.uuidString))
    return entry
  }
}

/// Derived locally from the ordered notes. Never infer visual clarity from image pixels.
struct OpticalReview {
  struct Observation {
    let number: Int
    let cm: Int?
    var rating: String?
    var sameTarget = false
    var conflicting = false

    mutating func record(_ words: String) {
      var text = words.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        .replacingOccurrences(of: "’", with: "'")
      for marker in ["அதே பொருள்", "அதே திரை", "அதே எழுத்து", "adhe porul", "same target", "same object", "same screen", "same text", "वही चीज़", "वही चीज", "वही स्क्रीन", "wahi cheez", "wahi screen"] {
        if text == marker { sameTarget = true; return }
        if text.hasPrefix(marker + " ") || text.hasPrefix(marker + ",") || text.hasPrefix(marker + ".") {
          text = String(text.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
          if Self.label(text) != nil { sameTarget = true }
          break
        }
      }
      if ["வேறு பொருள்", "different target", "different object", "अलग चीज़"].contains(text) { conflicting = true }
      guard let value = Self.label(text) else { return }
      if let rating, rating != value { conflicting = true }
      rating = value
    }

    static func label(_ text: String) -> String? {
      switch text {
      case "தெளிவு", "தெளிவாக இருக்கிறது", "தெளிவாக தெரிகிறது", "தெளிவாகத் தெரிகிறது", "தெளிவா தெரியுது", "நல்லா தெரியுது", "clear ah irukku", "it looks clear", "it is clear now", "it's clear now", "i can see it clearly", "साफ दिख रहा है", "साफ़ दिख रहा है", "saaf dikh raha hai", "clear hai", "clear", "it's clear", "it is clear", "i can see clearly", "clear now", "साफ है", "साफ़ है", "saaf hai": return "Clear"
      case "மங்கலாக இருக்கிறது", "மங்கலாக தெரிகிறது", "மங்கலாகத் தெரிகிறது", "மங்கலா தெரியுது", "தெளிவா தெரியல", "தெளிவாக இல்லை", "மங்கலா இருக்கு", "blur ah irukku", "it looks blurry", "it's still blurry", "it is not clear", "i can't see clearly", "i cannot see clearly", "i can't see it clearly", "it's blurred", "blurry hai", "clear nahi hai", "साफ नहीं दिख रहा है", "साफ़ नहीं दिख रहा है", "धुंधला दिख रहा है", "blurry", "blurred", "it's blurry", "it is blurry", "not clear", "it's not clear", "धुंधला है", "धुंधला", "dhundhla hai": return "Blurry"
      case "இப்போது தெளிவாக தெரிகிறது", "இப்போ நல்லா தெரியுது", "it looks clearer", "it's clearer now", "this is clearer", "it is clearer", "clearer", "it is clearer now", "it's clearer", "more clear", "ज़्यादा साफ़", "बेहतर": return "Clearer"
      case "worse", "less clear", "और धुंधला": return "Less clear"
      case "same", "unchanged", "वैसा ही": return "Unchanged"
      case "தெரியவில்லை", "தெரியல", "unsure", "not sure", "पता नहीं": return "Unsure"
      default: return nil
      }
    }
    var line: String {
      let distance = cm.map { "≈\($0) cm" } ?? "Unmeasured"
      let clarity = conflicting ? "Check conflicting notes" : rating ?? "See notes for clarity"
      return "Photo \(number)   ·   \(distance)   ·   \(clarity)"
    }
  }

  let observations: [Observation]
  let taskNote: String?
  var nextPrompt: String? {
    guard let row = observations.last else { return nil }
    if row.conflicting { return "Check the conflicting ratings for photo \(row.number). Tap Edit to correct a note." }
    if row.rating == nil { return "How clear was photo \(row.number)? Say clear, blurry or unsure." }
    if row.cm == nil { return "No distance for photo \(row.number). Retake it with a distance for comparison." }
    guard observations.count > 1 else { return nil }
    let previous = observations[observations.count - 2]
    guard let cm = previous.cm, let rating = previous.rating, ["Clear","Blurry"].contains(rating),
      !previous.conflicting, row.rating != "Unsure" else { return nil }
    if cm == row.cm { return "Both camera distances are the same. Try a different position." }
    if !row.sameTarget { return "If both photos show the same detail, say “same target” to compare." }
    return nil
  }
  let comparisons: [String]
  let recommendations: [String]
  let explanation: [String]
  static let limitation = "Distance is estimated from the camera to the scene. Confirm eye-to-target distance separately. Clarity is self-reported. No acuity, diagnosis or lens power is derived."

  init(_ moments: [ReportMoment], prescription: Prescription? = nil, scenes: [UUID: SceneEvidence] = [:]) {
    taskNote = moments.prefix(while: { !$0.isPhoto }).compactMap(\.words).first
    var rows: [Observation] = []
    for moment in moments {
      if let words = moment.words {
        if !rows.isEmpty { rows[rows.count - 1].record(words) }
      } else {
        rows.append(Observation(number: rows.count + 1, cm: moment.cm))
      }
    }
    observations = rows
    var findings: [String] = []
    for (first, next) in zip(rows, rows.dropFirst()) {
      guard next.sameTarget, !first.conflicting, !next.conflicting,
        let a = first.cm, let b = next.cm, a != b,
        let before = first.rating, ["Clear","Blurry"].contains(before),
        let after = next.rating, after != "Unsure" else { continue }
      let change = b < a ? "shorter" : "longer"
      findings.append("Photos \(first.number)–\(next.number), same target per wearer. \(before) at ≈\(a) cm, then \(after.lowercased()) at ≈\(b) cm. Camera distance was ≈\(abs(a-b)) cm \(change).")
    }
    comparisons = findings
    var reasons: [String] = []
    if findings.isEmpty {
      reasons.append("There is no confirmed pair of ratings at different distances for the same target. The record cannot establish whether clarity changed with viewing distance.")
    } else {
      reasons.append("Changing viewing distance can change both the focusing demand and the apparent size of the detail. A change in clarity alone cannot identify a prescription error. Confirm that the wearer moved with the camera.")
    }
    if let prescription {
      reasons.append(prescription.context)
      if let values = prescription.checked, values.valid {
        reasons.append("Transcribed and checked by the wearer. Verify against the original before use.")
        reasons += values.lines
      }
    }
    let photos = moments.filter(\.isPhoto)
    for (i, photo) in photos.enumerated() {
      if let scene = scenes[photo.id] { reasons.append("Photo \(i+1) · " + scene.summary) }
    }
    if !scenes.isEmpty {
      reasons.append("Image features describe the camera exposure. They cannot measure room illumination, glare or the wearer’s visual acuity.")
    }
    explanation = reasons
    var tasks: [String] = []
    if let lens = prescription?.checked, lens.valid, !lens.fields[3].isEmpty || !lens.fields[7].isEmpty {
      tasks.append("An ADD value was transcribed. Confirm the intended near task and whether the wearer was looking through the intended part of the lens.")
    }
    if prescription != nil {
      tasks.append("Check the date and intended use of the prescription. Review each eye’s sphere, cylinder and axis, plus any near addition. Confirm which lens area was used for the task.")
    }
    if Activity.suggest(moments.compactMap(\.words).joined(separator: " ")) == .screen {
      tasks.append("For the reported screen task, reproduce the usual font size, zoom, gaze angle and glare. Check whether the difficulty persists at the usual working distance.")
    }
    for (i, photo) in photos.enumerated() {
      guard let scene = scenes[photo.id], !rows[i].conflicting, let rating = rows[i].rating,
        ["Blurry", "Less clear"].contains(rating) else { continue }
      let position = photo.cm.map { " at ≈\($0) cm from the camera" } ?? ""
      let detail = scene.textRegions > 0 ? "letter size and contrast" : "the target and detail that was difficult to resolve"
      let light = scene.bright >= 15 ? " Ask about reflections or bright backgrounds." :
        scene.dark >= 50 ? " Ask whether more light changed visibility." : ""
      tasks.append("Photo \(i+1) · Wearer reported “\(rating)”\(position). Recheck \(detail).\(light)")
    }
    if !findings.isEmpty {
      tasks.append("Repeat the same task at both recorded positions with habitual correction. Verify actual eye distances, keeping text size and lighting constant.")
    } else {
      tasks.append("Confirm the difficult task and usual glasses. Record two eye-to-target distances with the same target, lighting and text size. Ask about clarity at each.")
    }
    if rows.contains(where: { $0.conflicting }) {
      tasks.append("Resolve conflicting responses with the wearer before interpreting those photos.")
    }
    if rows.contains(where: { !$0.conflicting && ["Blurry","Less clear"].contains($0.rating ?? "") }) {
      tasks.append("If blur repeats, ask the optometrist to check vision with current correction at the symptomatic distance and assess focusing and eye coordination as appropriate.")
    }
    recommendations = tasks
  }
}

struct Prescription: Codable {
  enum Wear: String, Codable, CaseIterable {
    case unknown = "Unsure or varied"
    case worn = "Yes, throughout"
    case other = "No"
  }
  let pages: [Data]
  var wear: Wear = .unknown
  var checked: LensDraft?

  var context: String {
    switch wear {
    case .unknown: return "The wearer has not confirmed consistent use of the attached prescription. Establish which glasses were worn for each observation."
    case .worn: return "The wearer reports using glasses made to this prescription throughout. Verify the actual lenses against the document before interpreting the observations."
    case .other: return "The wearer reports that these glasses were not used. The observations cannot establish performance with this prescription. Repeat the task with the prescribed correction if appropriate."
    }
  }
}

extension DiaryStore {
  func prescription(_ entry: DiaryEntry) throws -> Prescription? {
    let url = root.appendingPathComponent(entry.id.uuidString).appendingPathComponent("prescription.plist")
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    return try PropertyListDecoder().decode(Prescription.self, from: Data(contentsOf: url))
  }

  func savePrescription(_ value: Prescription?, for entry: DiaryEntry) throws {
    let folder = root.appendingPathComponent(entry.id.uuidString)
    let url = folder.appendingPathComponent("prescription.plist")
    guard entry.moments != nil else { throw DiaryError.invalidMedia }
    guard let value else {
      if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
      return
    }
    guard (1...4).contains(value.pages.count), value.pages.allSatisfy({ !$0.isEmpty }) else {
      throw DiaryError.invalidMedia
    }
    #if os(iOS)
    var excluded = URLResourceValues()
    excluded.isExcludedFromBackup = true
    var directory = folder
    try directory.setResourceValues(excluded)
    #endif
    let bytes = try PropertyListEncoder().encode(value)
    try bytes.write(to: url, options: [.atomic, .completeFileProtection])
  }
}

/// Only values the wearer explicitly checks are persisted with the prescription.
struct LensDraft: Codable, Equatable {
  static let names = ["SPH", "CYL", "AXIS", "ADD"]
  static let eyes = ["OD", "OS"]
  var fields = Array(repeating: "", count: 8)
  var valid: Bool {
    guard fields.count == 8, fields.contains(where: { !$0.isEmpty }) else { return false }
    return fields.enumerated().allSatisfy { index, value in
      if value.isEmpty { return true }
      if index % 4 == 2 {
        return value.range(of: #"^[0-9]{1,3}$"#, options: .regularExpression) != nil && (Int(value) ?? 181) <= 180
      }
      return value.range(of: #"^[+-][0-9]{1,2}(\.[0-9]{1,2})?$"#, options: .regularExpression) != nil
    }
  }
  var lines: [String] {
    guard valid else { return [] }
    return Self.eyes.enumerated().compactMap { i, eye in
      let values = Self.names.enumerated().compactMap { j, name -> String? in
        let value = fields[4*i+j]
        return value.isEmpty ? nil : name + " " + value + (j == 2 ? "°" : " D")
      }
      return values.isEmpty ? nil : eye + "   " + values.joined(separator: "   ")
    }
  }

  static func extract(_ pages: [[String]]) -> LensDraft {
    var result = LensDraft()
    var seen = Set<Int>()
    for page in pages {
      var columns: [String] = []
      for row in page {
        let tokens = row.uppercased().replacingOccurrences(of: "−", with: "-")
          .replacingOccurrences(of: "°", with: "").split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard let first = tokens.first else { continue }
        if tokens.contains("SPH") {
          columns = ["EYE", "RX"].contains(first) ? Array(tokens.dropFirst()) : tokens
          if !columns.allSatisfy(Self.names.contains) || Set(columns).count != columns.count { columns = [] }
          continue
        }
        guard let i = ["OD":0, "RE":0, "RIGHT":0, "OS":1, "LE":1, "LEFT":1][first] else {
          columns = []
          continue
        }
        guard seen.insert(i).inserted else {
          for j in 0..<4 { result.fields[i*4+j] = "" }
          continue
        }
        guard !columns.isEmpty, tokens.count == columns.count + 1 else { continue }
        var draft = LensDraft()
        for (column, value) in zip(columns, tokens.dropFirst()) {
          if let j = Self.names.firstIndex(of: column) { draft.fields[i*4+j] = value }
        }
        if draft.valid {
          for j in 0..<4 { result.fields[i*4+j] = draft.fields[i*4+j] }
        }
      }
    }
    return result
  }
}

struct SceneEvidence {
  let labels: [String]
  let textRegions: Int
  let dark: Int
  let bright: Int
  var clip: String? = nil
  static func match(_ scores: [(String,Float)]) -> String? {
    guard scores.count >= 2, scores[0].1 >= 0.22, scores[0].1 - scores[1].1 >= 0.015 else { return nil }
    switch scores[0].0 {
    case "laptop screen", "monitor", "phone", "tablet", "printed page", "book", "newspaper", "street sign", "package label":
      return scores[0].0
    default: return nil
    }
  }
  var subject: String? {
    if let clip { return clip }
    for label in labels {
      switch label.lowercased() {
      case "computer", "laptop", "computer_screen", "monitor", "screen", "desktop_computer": return "computer or screen"
      case "mobile_phone", "cellular_telephone", "smartphone", "tablet_computer": return "phone or tablet"
      case "paper", "document", "book", "newspaper", "magazine": return "printed material"
      case "sign", "signboard", "street_sign", "traffic_sign": return "sign"
      default: continue
      }
    }
    return nil
  }
  var summary: String {
    let target = subject.map { "Possible " + $0 + (clip == nil ? " (Vision)" : " (CLIP)") } ?? "Target uncertain"
    let text = textRegions > 0 ? "text-like regions detected" : "no text regions detected"
    return "\(target), \(text). Dark pixels \(dark)%, near-white pixels \(bright)%."
  }
}
