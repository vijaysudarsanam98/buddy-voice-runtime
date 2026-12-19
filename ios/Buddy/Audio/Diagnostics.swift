import AVFoundation
import FoundationModels
import Speech
import SwiftUI

@MainActor
final class Diagnostics: ObservableObject {
  enum Event: String, Codable {
    case launched, diaryLoaded, diaryUnavailable, memoryUnavailable
    case speechPermissionNeeded, recognitionUnavailable, noAudioInput, audioFailed
    case wakeListening, wakeDetected, listening, speechFinished, speechFailed, speechTimeout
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

  static func tamilCheck() async {
    func tamil(_ locales: [Locale]) -> Bool { locales.contains { $0.identifier.hasPrefix("ta_") || $0.identifier.hasPrefix("ta-") } }
    var result = [
      "speech": recognizer("ta-IN") != nil,
      "available": recognizer("ta-IN")?.isAvailable == true,
      "voice": !Voice.choices("ta-IN").isEmpty,
      "languageModel": SystemLanguageModel.default.supportsLocale(Locale(identifier: "ta-IN"))
    ]
    #if DEBUG
    func write() {
      try? JSONEncoder().encode(result).write(to:URL.cachesDirectory.appendingPathComponent("tamil-capabilities.json"),options:.atomic)
    }
    write()
    result["dictationInstalled"] = tamil(await DictationTranscriber.installedLocales)
    result["transcriberInstalled"] = tamil(await SpeechTranscriber.installedLocales)
    write()
    result["dictationSupported"] = tamil(await DictationTranscriber.supportedLocales)
    result["transcriberSupported"] = tamil(await SpeechTranscriber.supportedLocales)
    if ProcessInfo.processInfo.environment["BUDDY_INSTALL_TAMIL"] == "1" {
      result["installationStarted"] = true
      write()
      result["installationComplete"] = await prepareTamil()
      result["transcriberInstalled"] = tamil(await SpeechTranscriber.installedLocales)
    }
    write()
    if result["transcriberInstalled"] == true && ProcessInfo.processInfo.environment["BUDDY_INSTALL_TAMIL"] == "1" {
      result["syntheticTamil"] = await Voice.checkTamilAudio()
      write()
    }
    #endif
  }

  static func tamilLocale() async -> Locale? {
    if let installed = await SpeechTranscriber.installedLocales.first(where: { $0.language.languageCode?.identifier == "ta" }) {
      return installed
    }
    let locales = await SpeechTranscriber.supportedLocales.filter { $0.language.languageCode?.identifier == "ta" }
    return locales.first(where: { $0.region?.identifier == "IN" }) ?? locales.first
  }

  static func prepareTamil(progress: ((Int) -> Void)? = nil) async -> Bool {
    guard let locale = await tamilLocale() else { return false }
    let module = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [])
    do {
      if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
        let observer = Task {
          while !Task.isCancelled {
            let percent = Int(100 * max(0, min(1, request.progress.fractionCompleted)))
            progress?(percent)
            #if DEBUG
            try? Data(String(percent).utf8).write(to: URL.cachesDirectory.appendingPathComponent("tamil-progress.txt"), options: .atomic)
            #endif
            try? await Task.sleep(for: .seconds(1))
          }
        }
        defer { observer.cancel() }
        try await request.downloadAndInstall()
      }
      return await AssetInventory.status(forModules: [module]) == .installed
    } catch { return false }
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
  @State private var tamilInstalled = false
  @ObservedObject private var health = Diagnostics.shared
  var body: some View {
    List {
      Section("On-device capabilities") {
        LabeledContent("Tamil voice", value: Voice.choices("ta-IN").first?.name ?? "Unavailable")
        LabeledContent("Language model", value: Diagnostics.modelStatus)
        LabeledContent("Tamil input", value: tamilInstalled ? "On device" : "Select தமிழ் and tap Speak on Wi-Fi")
          .task { tamilInstalled = await SpeechTranscriber.installedLocales.contains { $0.language.languageCode?.identifier == "ta" } }
        ForEach(["en-IN", "hi-IN"], id: \.self) { locale in
          LabeledContent(
            locale,
            value: Diagnostics.recognizer(locale)?.locale.identifier ?? "Offline speech unavailable"
          )
        }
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
