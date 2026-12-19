import Foundation

enum Activity: String, CaseIterable, Codable {
  case screen = "Screen"
  case menu = "Menu"
  case label = "Packaging"
  case document = "Document"
  case sign = "Sign"
  case other = "Other"

  var hindiName: String {
    switch self {
    case .screen: return "स्क्रीन"
    case .menu: return "मेन्यू"
    case .label: return "पैकेट"
    case .document: return "दस्तावेज़"
    case .sign: return "बोर्ड"
    case .other: return "अन्य"
    }
  }

  static func suggest(_ note: String) -> Activity {
    let lower = note.lowercased()
    let words: [(Activity, [String])] = [
      (.screen, ["laptop", "screen", "computer", "monitor", "phone", "स्क्रीन", "लैपटॉप"]),
      (.menu, ["menu", "मेन्यू", "मेनू"]),
      (.label, ["label", "packet", "package", "ingredients", "लेबल"]),
      (.document, ["book", "paper", "document", "bill", "किताब"]),
      (.sign, ["signboard", "sign ", "slide", "board", "बोर्ड"]),
    ]
    return words.first { $0.1.contains(where: lower.contains) }?.0 ?? .other
  }
}

struct SpokenCapture: Equatable {
  enum Kind { case photo, video }
  let kind: Kind
  let note: String

  static func parse(_ input: String) -> Self? {
    guard !DiaryStore.sensitive(input) else { return nil }
    let punctuation = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
    var phrase = input.trimmingCharacters(in: punctuation)
    for prefix in ["hey buddy", "buddy", "बडी", "please"] {
      if let range = phrase.range(
        of: prefix + #"(?=[\s,.!]|$)"#, options: [.anchored, .regularExpression, .caseInsensitive])
      {
        phrase = String(phrase[range.upperBound...]).trimmingCharacters(in: punctuation)
      }
    }
    let commands: [(Kind, String)] = [
      (
        .photo,
        #"(?i)^(?:(?:take|capture|snap) (?:a |an |the )?(?:photo|picture|image)|capture what i(?: am|.m) looking at|capture this|photo (?:lo|kheencho)|फ़?ोटो (?:लो|खींचो))"#
      ),
      (
        .video,
        #"(?i)^(?:(?:record|capture|start) (?:a |an |the )?(?:short )?(?:video|clip)|video (?:banao|lo)|वीडियो (?:बनाओ|लो))"#
      ),
    ]
    for (kind, pattern) in commands {
      guard let match = phrase.range(of: pattern + #"(?=$|[\s,.!।])"#, options: .regularExpression)
      else { continue }
      let note = String(phrase[match.upperBound...]).trimmingCharacters(in: punctuation)
      let lower = note.lowercased().replacingOccurrences(of: "’", with: "'")
      guard !["don't", "do not", "cancel", "stop", "मत", "रुको"].contains(where: lower.contains)
      else { return nil }
      return Self(kind: kind, note: note)
    }
    return nil
  }
}

enum DiaryDialogue {
  enum Step { case choose, describe, review }
  enum Action: Equatable { case compare, photo, video, read, save, cancel, describe, note(String), retry }

  static func interpret(_ raw: String, at step: Step) -> Action {
    guard !DiaryStore.sensitive(raw) else { return .retry }
    let value = raw.lowercased().trimmingCharacters(
      in: .punctuationCharacters.union(.whitespacesAndNewlines)
    )
    .replacingOccurrences(of: ",", with: "")
    if ["cancel", "stop", "never mind", "no", "cancel it", "discard", "रुको", "नहीं", "रहने दो", "nahi"]
      .contains(value)
    {
      return .cancel
    }
    if ["compare distances","compare distance","take another photo","compare","check distance","measure distance"].contains(value) { return .compare }
    if step == .choose, let command = SpokenCapture.parse(value) {
      return command.kind == .photo ? .photo : .video
    }
    switch step {
    case .choose:
      if [
        "photo", "a photo", "photo please", "take a photo", "picture", "photo lo", "फोटो", "फ़ोटो",
        "फोटो लो",
      ].contains(value) {
        return .photo
      }
      if ["video", "a video", "video please", "record a video", "clip", "वीडियो", "वीडियो लो", "video lo"]
        .contains(value)
      {
        return .video
      }
    case .review:
      if [
        "save", "save it", "save it please", "save it in my diary", "save it to my diary", "please save it", "save this", "yes save it",
        "remember it", "save kar do", "सेव करो", "सेव कर दो", "सेव",
      ].contains(value) {
        return .save
      }
      if ["change note", "change the note", "edit note", "change my note", "नोट बदलो"].contains(value)
      {
        return .describe
      }
      fallthrough
    case .describe:
      if [
        "read", "read it", "read it aloud", "read it out", "please read it", "read it for me", "read this", "read it to me", "read it please", "padho",
        "पढ़ो", "पढ़ कर सुनाओ", "पढ़कर सुनाओ",
      ].contains(value) {
        return .read
      }
      if step == .describe && raw.count <= 500 && !value.isEmpty
        && !["yes", "save", "save it", "सेव", "हाँ"].contains(value)
      {
        return .note(raw)
      }
    }
    return .retry
  }
}

enum DiaryQuery: Equatable {
  case byActivity(Activity)
  case capture, report, latest, history
  static func resolve(_ input: String) -> Self? {
    let text = input.lowercased().replacingOccurrences(of: "’", with: "'")
    func mentions(_ words: [String]) -> Bool { words.contains(where: text.contains) }
    if mentions([
      "vision report", "optometrist", "visual report", "मेरी रिपोर्ट", "विजन रिपोर्ट", "vision summary",
      "vision difficulties", "when did i struggle", "when have i had difficulty", "मेरी दृष्टि",
      "meri report", "vision problems batao", "when do i struggle", "visual difficulties",
      "vision problems", "when have i struggled",
    ]) {
      return .report
    }
    let activity = Activity.suggest(text)
    if activity != .other && mentions(["last ", "latest ", "show my ", "dikhao", "दिखाओ"])
      && mentions(["entry", "diary", "difficulty", "report about", "याद", "एंट्री"])
    {
      return .byActivity(activity)
    }
    if mentions([
      "last vision", "latest vision", "last diary", "latest diary", "last difficulty",
      "last visual", "पिछली एंट्री",
    ]) {
      return .latest
    }
    if mentions(["compare distances","compare distance","check distance","measure distance"]) { return .capture }
    if VisionConcern.matches(text) { return .capture }
    if mentions([
      "can't read the", "can't read this", "having trouble reading", "hard to read",
      "struggling with this", "cannot read this", "struggling to see", "struggling to read",
      "can't see this", "difficulty reading", "remember this difficulty", "new diary",
      "record a vision", "log a vision", "पढ़ नहीं", "दिख नहीं", "nahi dikh", "nahi padh",
    ]) {
      return .capture
    }
    if mentions(["vision diary", "visual diary", "vision history", "my diary", "मेरी डायरी"]) {
      return .history
    }
    return nil
  }
}

struct DiaryEntry: Codable, Identifiable {
  let id: UUID
  let date: Date
  let activity: Activity
  let note: String
  let hasVideo: Bool
  var comparison: Comparison? = nil
  var transcript: String? = nil
  var cameraCM: Int? = nil
  var moments: [ReportMoment]? = nil
}

struct DiaryReport {
  let entries: [DiaryEntry]
  let counts: [(Activity, Int)]
  init(items: [DiaryEntry], now: Date = Date()) {
    let start = Calendar.current.date(
      byAdding: .day, value: -6, to: Calendar.current.startOfDay(for: now))!
    entries = items.filter { $0.date >= start && $0.date <= now }
    let grouped = Dictionary(grouping: entries, by: \.activity)
    counts = Activity.allCases.compactMap { key in grouped[key].map { (key, $0.count) } }
      .sorted { $0.1 > $1.1 }
  }
  var hindiSummary: String {
    guard !entries.isEmpty else { return "पिछले सात दिनों में कोई एंट्री नहीं है।" }
    return "पिछले सात दिनों में दर्ज की गई दिक्कतें। "
      + counts.map { "\($0.0.hindiName), \($0.1)" }.joined(separator: "। ") + "।"
  }

  var summary: String {
    guard !entries.isEmpty else { return "No entries recorded in the past seven days." }
    return "Reported in the past seven days. "
      + counts.map { "\($0.0.rawValue), \($0.1)" }.joined(separator: ". ") + "."
  }
}

enum DiaryError: Error { case invalidNote, invalidMedia }

struct DiaryStore {
  let root: URL
  private let fm = FileManager.default
  private func folder(_ item: DiaryEntry) -> URL { root.appendingPathComponent(item.id.uuidString) }
  func photo(_ item: DiaryEntry) -> URL { folder(item).appendingPathComponent("photo.jpg") }
  func secondPhoto(_ item:DiaryEntry) -> URL { folder(item).appendingPathComponent("second.jpg") }
  func video(_ item: DiaryEntry) -> URL { folder(item).appendingPathComponent("clip.mov") }

  static func sensitive(_ text: String) -> Bool {
    return Brain.containsCredential(text)
      || text.range(
        of: #"(?i)\b(o\s*t\s*p|p\s*i\s*n|pass\s*word|secret|पासकोड)\b|(?:\d[\s-]*){4}"#,
        options: .regularExpression) != nil
  }

  func load() throws -> [DiaryEntry] {
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    let paths = try fm.contentsOfDirectory(
      at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
    return try paths.filter { UUID(uuidString: $0.lastPathComponent) != nil }.map { path in
      let data = try Data(contentsOf: path.appendingPathComponent("entry.json"))
      let item = try JSONDecoder().decode(DiaryEntry.self, from: data)
      guard item.id.uuidString == path.lastPathComponent else { throw DiaryError.invalidMedia }
      return item
    }.sorted { $0.date > $1.date }
  }

  func save(note: String, activity: Activity, photo: Data, clip: URL?, date: Date = Date(), comparison:Comparison? = nil, second:Data? = nil, transcript:String? = nil, cameraCM:Int? = nil) throws
    -> DiaryEntry
  {
    let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= 500, !Self.sensitive(trimmed), !Self.sensitive(transcript ?? "") else {
      throw DiaryError.invalidNote
    }
    guard !photo.isEmpty, (comparison == nil) == (second == nil), second?.isEmpty != true else { throw DiaryError.invalidMedia }
    let item = DiaryEntry(
      id: UUID(), date: date, activity: activity, note: trimmed, hasVideo: clip != nil, comparison:comparison, transcript:transcript, cameraCM:cameraCM)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    let staging = root.appendingPathComponent(".draft-" + item.id.uuidString)
    try fm.createDirectory(at: staging, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: staging) }
    try photo.write(to: staging.appendingPathComponent("photo.jpg"))
    if let second { try second.write(to: staging.appendingPathComponent("second.jpg")) }
    if let clip { try fm.copyItem(at: clip, to: staging.appendingPathComponent("clip.mov")) }
    try JSONEncoder().encode(item).write(to: staging.appendingPathComponent("entry.json"))
    try fm.moveItem(at: staging, to: folder(item))
    return item
  }

  func delete(_ item: DiaryEntry) throws { try fm.removeItem(at: folder(item)) }
}
