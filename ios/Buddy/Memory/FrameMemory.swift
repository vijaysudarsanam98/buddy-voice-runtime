import Foundation

struct FrameTry: Identifiable, Codable, Equatable {
    let id: UUID
    let frameID: UUID
    let sequence: Int
    let name: String
    let location: String?
    let observed: Date
}

struct FrameStore {
    let root: URL
    private let fm = FileManager.default

    func prepare() throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        var directory = root
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try directory.setResourceValues(attributes)
    }

    func history() throws -> [FrameTry] {
        let entries = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        return try entries.filter { UUID(uuidString: $0.lastPathComponent) != nil }.map {
            try JSONDecoder().decode(FrameTry.self, from: Data(contentsOf: $0.appendingPathComponent("record.json")))
        }.sorted { $0.sequence < $1.sequence }
    }

    func image(_ item: FrameTry) -> URL {
        root.appendingPathComponent(item.id.uuidString).appendingPathComponent("frame.jpg")
    }

    func save(image: Data, name: String, location: String, existing: UUID?) throws -> FrameTry {
        let history = try history()
        guard !image.isEmpty else { throw CocoaError(.fileWriteUnknown) }
        let previous = history.last { $0.frameID == existing }
        if existing != nil && previous == nil { throw CocoaError(.fileNoSuchFile) }
        let sequence = (history.last?.sequence ?? 0) + 1
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let place = location.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = FrameTry(id: UUID(), frameID: existing ?? UUID(), sequence: sequence,
                            name: previous?.name ?? (label.isEmpty ? "Frame \(sequence)" : String(label.prefix(80))),
                            location: place.isEmpty ? nil : String(place.prefix(100)), observed: Date())
        let staging = root.appendingPathComponent(".pending-" + item.id.uuidString)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { if fm.fileExists(atPath: staging.path) { try? fm.removeItem(at: staging) } }
        try image.write(to: staging.appendingPathComponent("frame.jpg"))
        try JSONEncoder().encode(item).write(to: staging.appendingPathComponent("record.json"))
        try fm.moveItem(at: staging, to: root.appendingPathComponent(item.id.uuidString))
        return item
    }
}

enum FrameRecall: Equatable {
    case show(FrameTry), message(String)

    static func normalized(_ input: String) -> String {
        input.lowercased().components(separatedBy: CharacterSet.alphanumerics.union(.nonBaseCharacters).inverted)
            .filter { !$0.isEmpty }.joined(separator: " ")
    }
    static func resolve(_ input: String, history: [FrameTry]) -> Self? {
        let text = " " + normalized(input) + " "
        func has(_ word: String) -> Bool { text.contains(" " + word + " ") }
        let mentionsFrame = ["frame","frames","glasses","pair","फ्रेम","chashma","चश्मा"].contains(where:has)
        let matches = history.filter { item in
            item.name.range(of: #"^Frame [0-9]+$"#, options: .regularExpression) == nil && has(normalized(item.name))
        }
        let recallCue = ["show","recall","where","find","which","tried","पहना","dikhao","दिखाओ","कहाँ"].contains(where:has)
        let startsWithFrame = ["frame","frames","फ्रेम"].contains { normalized(input).hasPrefix($0 + " ") }
        guard (recallCue && (mentionsFrame || !matches.isEmpty)) || startsWithFrame else { return nil }
        guard !history.isEmpty else { return .message("You haven’t saved any frames yet.") }
        if let only = matches.last, matches.allSatisfy({ $0.frameID == only.frameID }) {
            return .show(only)
        }
        if !matches.isEmpty {
            return .message("Several frames have that name. Ask for a try-on number.")
        }
        let ordinals = ["first","second","third","fourth","fifth","sixth","seventh","eighth","ninth","tenth"]
        var seq = ordinals.firstIndex(where:has).map { $0 + 1 }
        for (word,n) in [("पहला",1),("पहले",1),("pehla",1),("दूसरा",2),("dusra",2),("one",1),("two",2),("three",3)] where has(word) { seq = n }
        if let token = text.split(separator:" ").first(where:{ $0.first?.isNumber == true }) {
            seq = Int(token.prefix(while: { $0.isNumber }))
        }
        if seq == nil {
            let spokenNumber = NumberFormatter()
            spokenNumber.locale = Locale(identifier:"en_IN")
            spokenNumber.numberStyle = .spellOut
            if let start = text.range(of:" frame ") {
                let suffix = text[start.upperBound...].trimmingCharacters(in:.whitespaces)
                    .replacingOccurrences(of:"number ",with:"",options:.anchored)
                seq = spokenNumber.number(from:suffix)?.intValue
            }
        }
        if let seq { return history.first(where: { $0.sequence == seq }).map(Self.show) ?? .message("I have no saved try-on numbered \(seq).") }
        if ["last","latest","आखिरी","aakhri"].contains(where:has), let last = history.last { return .show(last) }
        return .message("Ask for a saved name or try-on number, for example, show frame two.")
    }
    static func description(_ item: FrameTry, history: [FrameTry]) -> String {
        let place = history.last { $0.frameID == item.frameID && $0.location != nil }?.location
        return "\(item.name), try-on \(item.sequence). " + (place.map { "Last recorded at \($0)." } ?? "Location hasn’t been recorded.")
    }
}
