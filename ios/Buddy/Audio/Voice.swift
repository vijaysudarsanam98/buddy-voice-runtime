import AVFoundation
import Accelerate
import os

private final class MicActivity: Sendable {
  private let stamp = OSAllocatedUnfairLock<Double?>(initialState: nil)
  var last: Double? { stamp.withLock { $0 } }

  func observe(_ buffer: AVAudioPCMBuffer) {
    guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
    var rms: Float = 0
    vDSP_rmsqv(samples, vDSP_Stride(buffer.stride), &rms, vDSP_Length(buffer.frameLength))
    if rms > 0.009 {
      let now = ProcessInfo.processInfo.systemUptime
      stamp.withLock { $0 = now }
    }
  }
}
import Speech
import SwiftUI

@MainActor
final class Voice: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
  @Published var status = "Ready"
  @Published var listening = false
  @Published private(set) var waitingForWake = false
  @Published private(set) var wakeSession = false
  private var wakeErrors = 0
  private var wakeStarted = Date()
  let speaker = AVSpeechSynthesizer()
  private let engine = AVAudioEngine()
  private var activeRecognizer: SFSpeechRecognizer?
  private var wakeTurn = WakeTurn()
  private var recognition: SFSpeechRecognitionTask?
  private var request: SFSpeechAudioBufferRecognitionRequest?
  private var timer: Task<Void, Never>?
  private var deadline: Task<Void, Never>?
  private let speechLocale = Voice.english
  private var speechStart: ((Double) -> Void)?
  private var speakingID: ObjectIdentifier?
  private var followUp: ((String) -> Void)?
  private var captureID = UUID()
  private var installedTap = false
  private var activity = MicActivity()
  private(set) var lastSpeechEnd: Double?
  private var latest = ""
  private var finalizing = false
  @Published private(set) var recognitionLocale = ""
  static let english = "en-IN"
  static let opticalHints = ["Buddy", "optometrist", "blurry", "blurred vision", "eye strain",
    "glare", "spectacles", "prescription", "progressive lenses", "same target",
    "take a photo", "take another photo", "start a report", "end report", "laptop screen"]
  private var finish: ((String) -> Void)?
  override init() {
    super.init()
    speaker.delegate = self
  }
  private func configureVoiceProcessing() {
    // Configure before reading the format. Unsupported routes retain normal input.
    guard !engine.isRunning, !installedTap else { return }
    let mic = engine.inputNode
    if !mic.isVoiceProcessingEnabled { try? mic.setVoiceProcessingEnabled(true) }
    if mic.isVoiceProcessingEnabled { mic.isVoiceProcessingAGCEnabled = false }
  }

  func cancel() {
    wakeSession = false
    waitingForWake = false
    captureID = UUID()
    deadline?.cancel()
    speakingID = nil
    speechStart = nil
    followUp = nil
    timer?.cancel()
    if installedTap {
      engine.inputNode.removeTap(onBus: 0)
      installedTap = false
    }
    engine.stop()
    request?.endAudio()
    recognition?.cancel()
    recognition = nil
    activeRecognizer = nil
    wakeTurn = WakeTurn()
    request = nil
    finish = nil
    latest = ""
    finalizing = false
    recognitionLocale = ""
    listening = false
    speaker.stopSpeaking(at: .immediate)
    status = "Ready"
  }
  // End the audio stream first so the recognizer can revise its partial hypothesis.
  func commit() {
    guard !finalizing, request != nil, recognition != nil else { return }
    finalizing = true
    timer?.cancel()
    deadline?.cancel()
    if installedTap {
      engine.inputNode.removeTap(onBus: 0)
      installedTap = false
    }
    engine.stop()
    status = "Finishing speech…"
    let id = captureID
    listening = false
    request?.endAudio()
    deadline = Task {
      try? await Task.sleep(for: .milliseconds(1500))
      guard !Task.isCancelled, captureID == id, finalizing else { return }
      let restartWake = wakeSession
      cancel()
      if restartWake { Diagnostics.shared.add(.wakeRetry) }
      else { status = "Recognition stopped. Please repeat." }
    }
  }
  private func scheduleEnd(id: UUID, wake: Bool) {
    timer?.cancel()
    let endpoint = VoiceEndpoint(latest, wake: wake)
    let partial = ProcessInfo.processInfo.systemUptime
    timer = Task {
      while !Task.isCancelled, id == captureID, !finalizing {
        let now = ProcessInfo.processInfo.systemUptime
        let quiet = activity.last.map { Int((now - $0) * 1000) }
        let wait = endpoint.remaining(afterPartialMS: Int((now - partial) * 1000), quietMS: quiet)
        if wait == 0 { commit(); return }
        try? await Task.sleep(for: .milliseconds(wait))
      }
    }
  }

  private func deliverFinal() {
    lastSpeechEnd = activity.last
    let text = latest
    let action = finish
    let woke = wakeTurn.activated
    let language = speechLocale
    cancel()
    if woke && text.isEmpty, let action {
      speak(
        "I’m here. What’s wrong?",
        locale: language,
        thenListen: action)
      wakeSession = true
    } else if !text.isEmpty {
      Diagnostics.shared.add(.speechFinished)
      action?(text)
    }
  }
  func listen(
    locale: String, timed: Bool = false, wake: Bool = false, afterWake: Bool = false,
    onText: @escaping (String) -> Void
  ) async {
    cancel()
    let id = captureID
    activity = MicActivity()
    lastSpeechEnd = nil
    wakeSession = wake || afterWake
    waitingForWake = wake
    status = "Checking microphone"
    let mic: Bool
    if AVAudioApplication.shared.recordPermission == .granted { mic = true }
    else { mic = await AVAudioApplication.requestRecordPermission() }
    guard id == captureID, !Task.isCancelled else { return }
    var auth = SFSpeechRecognizer.authorizationStatus()
    if auth == .notDetermined {
      auth = await withCheckedContinuation { continuation in
        SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
      }
    }
    guard id == captureID, !Task.isCancelled else { return }
    guard mic, auth == .authorized else {
      Diagnostics.shared.add(.speechPermissionNeeded)
      status = "Allow microphone and speech in Settings"
      return
    }
    guard let recognizer = Diagnostics.recognizer(Self.english) else {
      Diagnostics.shared.add(.recognitionUnavailable)
      status = "Offline speech unavailable for this language. Type below."
      return
    }
    do {
      activeRecognizer = recognizer
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
      try session.setActive(true)
      configureVoiceProcessing()
      let req = SFSpeechAudioBufferRecognitionRequest()
      recognitionLocale = recognizer.locale.identifier
      req.taskHint = .dictation
      req.contextualStrings = Self.opticalHints + (wake ? ["Hey Buddy"] : [])
      req.requiresOnDeviceRecognition = true
      req.shouldReportPartialResults = true
      request = req
      let input = engine.inputNode
      let format = input.outputFormat(forBus: 0)
      guard format.sampleRate > 0, format.channelCount > 0 else {
        Diagnostics.shared.add(.noAudioInput)
        status = "Microphone unavailable"
        return
      }
      let meter = activity
      input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
        meter.observe(buffer)
        req.append(buffer)
      }
      installedTap = true
      try engine.start()
      finish = onText
      Diagnostics.shared.add(wake ? .wakeListening : .listening)
      listening = true
      status = (wake ? "Waiting for “Hey Buddy”" : "Listening")
      if wake {
        wakeStarted = Date()
        deadline = Task {
          try? await Task.sleep(for: .seconds(45))
          guard !Task.isCancelled, captureID == id, waitingForWake else { return }
          cancel()
        }
      } else if timed {
        deadline = Task {
          try? await Task.sleep(for: .seconds(12))
          guard !Task.isCancelled, captureID == id else { return }
          if latest.isEmpty {
            Diagnostics.shared.add(.speechTimeout)
            cancel()
          }
        }
      }
      recognition = recognizer.recognitionTask(with: req) { [weak self] result, error in
        Task { @MainActor in
          guard let self, self.captureID == id else { return }
          if let result {
            let transcript = result.bestTranscription.formattedString
            if wake {
              guard let command = self.wakeTurn.receive(transcript) else {
                if !self.waitingForWake || result.isFinal || error != nil { self.cancel() }
                return
              }
              if self.waitingForWake { Diagnostics.shared.add(.wakeDetected) }
              self.waitingForWake = false
              if !self.finalizing { self.deadline?.cancel() }
              self.wakeErrors = 0
              self.status = "Listening"
              self.latest = command
            } else {
              self.latest = transcript
            }
            self.timer?.cancel()
            if result.isFinal {
              self.deliverFinal()
              return
            }
            guard !self.finalizing else { return }
            self.scheduleEnd(id: id, wake: wake)
          }
          if let error {
            Diagnostics.shared.add(.speechFailed, code: (error as NSError).code)
            if wake || afterWake {
              self.wakeErrors =
                Date().timeIntervalSince(self.wakeStarted) < 3 ? self.wakeErrors + 1 : 0
              self.cancel()
              if self.wakeErrors >= 3 {
                self.status = "Wake listening paused. Toggle Hey Buddy to retry."
              }
              return
            }
            self.cancel()
            self.status = "Offline recognition stopped. Try typing."
          }
        }
      }
    } catch {
      cancel()
      Diagnostics.shared.add(.audioFailed, code: (error as NSError).code)
      status = "Audio input unavailable"
    }
  }
  static func choices(_ locale: String) -> [AVSpeechSynthesisVoice] {
    let language = String(locale.prefix(2))
    return AVSpeechSynthesisVoice.speechVoices().filter {
      $0.language.hasPrefix(language + "-") && !$0.voiceTraits.contains(.isPersonalVoice)
        && !$0.voiceTraits.contains(.isNoveltyVoice)
    }.sorted {
      if $0.language != $1.language {
        if $0.language == locale { return true }
        if $1.language == locale { return false }
      }
      if $0.quality != $1.quality { return $0.quality.rawValue > $1.quality.rawValue }
      if $0.gender != $1.gender { return $0.gender.rawValue > $1.gender.rawValue }
      return $0.name < $1.name
    }
  }
  private static var cachedVoices: [String: (String?, AVSpeechSynthesisVoice)] = [:]
  static func preferredVoice(_ locale: String) -> AVSpeechSynthesisVoice? {
    let saved = UserDefaults.standard.string(forKey: "buddy.voice." + locale)
    if let (selection, voice) = cachedVoices[locale], selection == saved { return voice }
    let selected = chooseVoice(locale, saved: saved)
    if let selected { cachedVoices[locale] = (saved, selected) }
    return selected
  }
  private static func chooseVoice(_ locale: String, saved: String?) -> AVSpeechSynthesisVoice? {
    let available = choices(locale)
    if let selected = available.first(where: { $0.identifier == saved }) { return selected }
    let standard = AVSpeechSynthesisVoice(language: locale)
    return available.first(where: { $0.language == locale && $0.quality != .default })
      ?? available.first(where: { $0.language == locale && $0.identifier != standard?.identifier })
      ?? available.first(where: { $0.quality != .default })
      ?? standard ?? available.first
  }
  func speak(_ text: String, locale: String, thenListen: ((String) -> Void)? = nil) {
    speakMeasured(text, locale: locale, onStart: nil, thenListen: thenListen)
  }

  func speakMeasured(_ text: String, locale: String, onStart: ((Double) -> Void)?, thenListen: ((String) -> Void)? = nil) {
    cancel()
    speechStart = onStart
    followUp = thenListen
    let u = AVSpeechUtterance(string: text)
    u.voice = Self.preferredVoice(Self.english)
    u.rate = AVSpeechUtteranceDefaultSpeechRate
    u.pitchMultiplier = 1.045
    u.prefersAssistiveTechnologySettings = false
    speakingID = ObjectIdentifier(u)
    Diagnostics.shared.add(.speaking)
    status = "Speaking"
    speaker.speak(u)
  }
  nonisolated func speechSynthesizer(
    _ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance
  ) {
    let started = ObjectIdentifier(utterance)
    let time = ProcessInfo.processInfo.systemUptime
    Task { @MainActor in
      guard self.speakingID == started else { return }
      self.speechStart?(time)
      self.speechStart = nil
    }
  }
  nonisolated func speechSynthesizer(
    _ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance
  ) {
    let finished = ObjectIdentifier(utterance)
    Task { @MainActor in
      guard self.speakingID == finished else { return }
      self.speakingID = nil
      Diagnostics.shared.add(.spoken)
      guard let reply = self.followUp else {
        self.status = "Ready"
        return
      }
      self.status = "Getting ready to listen"
      self.followUp = nil
      let id = self.captureID
      try? await Task.sleep(for: .milliseconds(150))
      guard id == self.captureID else { return }
      guard UIApplication.shared.applicationState == .active else {
        self.cancel()
        return
      }
      await self.listen(
        locale: self.speechLocale, timed: true, afterWake: self.wakeSession, onText: reply)
    }
  }
}
