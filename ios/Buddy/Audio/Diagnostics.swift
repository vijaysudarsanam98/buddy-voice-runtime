import AVFoundation
import FoundationModels
import Speech
import SwiftUI

@MainActor
final class Diagnostics: ObservableObject {
  enum Event: String, Codable {
    case launched, diaryLoaded, diaryUnavailable, memoryUnavailable
    case speechPermissionNeeded, recognitionUnavailable, noAudioInput, audioFailed
    case englishInputFallback, wakeRetry, wakeListening, wakeDetected, listening, speechFinished, speechFailed, speechTimeout
    case speaking, spoken, cameraRequested, cameraDenied, cameraCancelled
    case mediaReady, mediaFailed, saveRequested, saved, saveFailed, clarification
    case diaryCommand, captureCommand, localModel, localUnavailable, localFailed, readRequested
  }

  struct Record: Codable, Identifiable {
    let id: UUID
    let date: Date
    let event: Event
    let code: Int?
  }

  static let shared = Diagnostics()
  private let writer = DispatchQueue(label: "buddy.diagnostics", qos: .utility)
  private let path = URL.applicationSupportDirectory.appending(path: "BuddyPrivate/health.json")
  @Published private(set) var records: [Record] = []
  @Published private(set) var writeFailed = false

  private init() {
    if let data = try? Data(contentsOf: path),
      let saved = try? JSONDecoder().decode([Record].self, from: data)
    {
      records = saved
    }
  }

  func add(_ event: Event, code: Int? = nil) {
    records.insert(Record(id: UUID(), date: Date(), event: event, code: code), at: 0)
    if records.count > 60 { records.removeLast(records.count - 60) }
    let snapshot = records, file = path
    writer.async { [weak self] in
      let failed: Bool
      do {
        try JSONEncoder().encode(snapshot).write(to: file, options: [.atomic, .completeFileProtection])
        failed = false
      } catch { failed = true }
      Task { @MainActor [weak self] in
        if self?.writeFailed != failed { self?.writeFailed = failed }
      }
    }
  }

  static func recognizer(_ locale: String) -> SFSpeechRecognizer? {
    let locales = locale.hasPrefix("en") ? [locale, "en-US", "en-GB"] : [locale]
    for identifier in locales {
      if let engine = SFSpeechRecognizer(locale: Locale(identifier: identifier)),
        engine.locale.identifier.hasPrefix(String(identifier.prefix(2))), engine.supportsOnDeviceRecognition
      {
        return engine
      }
    }
    return nil
  }

  static var modelStatus: String {
    switch SystemLanguageModel.default.availability {
    case .available: return "Ready"
    case .unavailable(.appleIntelligenceNotEnabled): return "Apple Intelligence off"
    case .unavailable(.modelNotReady): return "Model preparing"
    case .unavailable(.deviceNotEligible): return "Device unsupported"
    default: return "Unavailable"
    }
  }
}

struct HealthView: View {
  @ObservedObject private var health = Diagnostics.shared
  var body: some View {
    List {
      Section("On-device capabilities") {
        LabeledContent("English voice", value: Voice.preferredVoice(Voice.english)?.name ?? "Unavailable")
        LabeledContent("Language model", value: Diagnostics.modelStatus)
        LabeledContent("English input", value: Diagnostics.recognizer(Voice.english)?.locale.identifier ?? "Offline speech unavailable")
        LabeledContent(
          "Microphone",
          value: AVAudioApplication.shared.recordPermission == .granted
            ? "Allowed" : "Needs permission")
        LabeledContent(
          "Camera",
          value: AVCaptureDevice.authorizationStatus(for: .video) == .authorized
            ? "Allowed" : "Needs permission")
      }
      Section("Recent events on this phone") {
        if health.writeFailed { Text("Could not persist diagnostics.") }
        ForEach(health.records) { record in
          HStack {
            Text(record.event.rawValue)
            if let code = record.code { Text(String(code)) }
            Spacer()
            Text(record.date, style: .time).foregroundStyle(.secondary)
          }.font(.caption.monospaced())
        }
      }
    }.navigationTitle("Diagnostics")
  }
}
