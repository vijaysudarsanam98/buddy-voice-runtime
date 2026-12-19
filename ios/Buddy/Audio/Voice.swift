import AVFoundation
import Accelerate
import os

// Keep only the timestamp of the last above-threshold microphone buffer.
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
  private var tamilInput: TamilInput?
  private var tamilTask: Task<Void, Never>?
  private var analyzer: SpeechAnalyzer?
  private var activeRecognizer: SFSpeechRecognizer?
  private var wakeTurn = WakeTurn()
  private var recognition: SFSpeechRecognitionTask?
  private var request: SFSpeechAudioBufferRecognitionRequest?
  private var timer: Task<Void, Never>?
  private var deadline: Task<Void, Never>?
  private var speechLocale = "en-IN"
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
  static func opticalHints(_ locale: String) -> [String] {
    locale.hasPrefix("hi")
      ? ["बडी", "चश्मा", "धुंधला", "साफ़ नहीं दिख रहा", "वही चीज़", "फोटो लो", "रिपोर्ट बंद करो", "लैपटॉप", "नज़र", "स्क्रीन"]
      : ["Buddy", "optometrist", "blurry", "blurred vision", "eye strain", "glare", "spectacles", "prescription", "progressive lenses", "same target", "take a photo", "take another photo", "start a report", "end report", "laptop screen"]
  }
  private var finish: ((String) -> Void)?
  override init() {
    super.init()
    speaker.delegate = self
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
    tamilTask?.cancel()
    tamilTask = nil
    tamilInput?.sink.finish()
    tamilInput = nil
    if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
    analyzer = nil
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
    guard !finalizing, tamilInput != nil || (request != nil && recognition != nil) else { return }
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
    if let analyzer, let tamilInput {
      tamilInput.sink.finish()
      Task { try? await analyzer.finalizeAndFinishThroughEndOfInput() }
    } else { request?.endAudio() }
    deadline = Task {
      try? await Task.sleep(for: .milliseconds(tamilInput == nil ? 1500 : 3500))
      guard !Task.isCancelled, captureID == id, finalizing else { return }
      cancel()
      status = "Recognition stopped. Please repeat."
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
        language.hasPrefix("ta") ? "சொல்லுங்க, என்ன பிரச்சனை?" : language.hasPrefix("hi")
          ? "हाँ, मैं यहाँ हूँ। बताइए, क्या दिक्कत है?" : "I’m here. What’s wrong?",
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
    speechLocale = locale
    wakeSession = wake || afterWake
    waitingForWake = wake
    status = "Checking microphone"
    let mic: Bool
    if AVAudioApplication.shared.recordPermission == .granted { mic = true }
    else { mic = await AVAudioApplication.requestRecordPermission() }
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
    if locale.hasPrefix("ta") {
      await listenTamil(id: id, wake: wake, timed: timed, onText: onText)
      return
    }
    guard let recognizer = Diagnostics.recognizer(locale) else {
      Diagnostics.shared.add(.recognitionUnavailable)
      status = "Offline speech unavailable for this language. Type below."
      return
    }
    do {
      activeRecognizer = recognizer
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
      try session.setActive(true)
      let req = SFSpeechAudioBufferRecognitionRequest()
      recognitionLocale = recognizer.locale.identifier
      req.taskHint = .dictation
      req.contextualStrings = Self.opticalHints(locale) + (wake ? ["Hey Buddy", "हे बडी"] : [])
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
      status = wake ? "Waiting for “Hey Buddy”" : "Listening"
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
  private func listenTamil(id: UUID, wake: Bool, timed: Bool, onText: @escaping (String) -> Void) async {
    status = "Preparing Tamil speech…"
    guard let locale = await Diagnostics.tamilLocale(), id == captureID else {
      if id == captureID { status = "Tamil unavailable. Type below." }
      return
    }
    let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [])
    let installed = await AssetInventory.status(forModules: [transcriber]) == .installed
    guard id == captureID else { return }
    if !installed {
      status = "Downloading Tamil speech…"
      let success = await Diagnostics.prepareTamil { percent in
        if self.captureID == id { self.status = "Downloading Tamil speech… \(percent)%" }
      }
      guard id == captureID else { return }
      guard success else { status = "Tamil unavailable. Connect to Wi-Fi and tap Speak."; return }
    }
    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
      try session.setActive(true)
      let mic = engine.inputNode
      let format = mic.outputFormat(forBus: 0)
      guard let output = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]),
        format.sampleRate > 0, format.channelCount > 0,
        let input = TamilInput(format, output) else { throw DiaryError.invalidMedia }
      guard id == captureID else { return }
      let processor = SpeechAnalyzer(modules: [transcriber])
      analyzer = processor
      tamilInput = input
      try await processor.start(inputSequence: input.stream)
      guard id == captureID else { await processor.cancelAndFinishNow(); return }
      finish = onText
      recognitionLocale = locale.identifier
      let meter = activity
      mic.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
        meter.observe(buffer)
        input.append(buffer)
      }
      installedTap = true
      try engine.start()
      listening = true
      status = wake ? "Waiting for “Hey Buddy”" : "Listening"
      Diagnostics.shared.add(wake ? .wakeListening : .listening)
      if wake || timed {
        deadline = Task {
          try? await Task.sleep(for: .seconds(wake ? 45 : 15))
          guard !Task.isCancelled, id == captureID else { return }
          if waitingForWake || latest.isEmpty { cancel() } else { commit() }
        }
      }
      tamilTask = Task {
        var confirmed = ""
        do {
          for try await result in transcriber.results {
            guard !Task.isCancelled, id == captureID else { return }
            let text = (confirmed + " " + String(result.text.characters)).trimmingCharacters(in: .whitespacesAndNewlines)
            if result.isFinal { confirmed = text }
            if wake {
              guard let command = WakePhrase.command(in: text) else { continue }
              if waitingForWake { Diagnostics.shared.add(.wakeDetected) }
              waitingForWake = false
              wakeTurn = WakeTurn()
              latest = wakeTurn.receive(text) ?? command
              if !finalizing { status = "Listening" }
            } else { latest = text }
            if finalizing { continue }
            scheduleEnd(id: id, wake: wake)
          }
          guard id == captureID, !Task.isCancelled else { return }
          if wake {
            guard let command = WakePhrase.command(in: confirmed) else { cancel(); return }
            latest = command
          } else { latest = confirmed }
          deliverFinal()
        } catch {
          if id == captureID { cancel(); status = "Tamil speech stopped. Tap Speak to retry." }
        }
      }
    } catch {
      if id == captureID { cancel(); status = "Tamil audio unavailable. Tap Speak to retry." }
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
    speechLocale = locale
    let u = AVSpeechUtterance(string: text)
    u.voice = Self.preferredVoice(locale)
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

// Convert microphone input to the SpeechAnalyzer format. The audio tap is serialized.
private final class TamilInput: @unchecked Sendable {
  let converter: AVAudioConverter
  let stream: AsyncStream<AnalyzerInput>
  let sink: AsyncStream<AnalyzerInput>.Continuation
  init?(_ from: AVAudioFormat, _ to: AVAudioFormat) {
    guard let converter = AVAudioConverter(from: from, to: to) else { return nil }
    self.converter = converter
    (stream, sink) = AsyncStream.makeStream(of: AnalyzerInput.self, bufferingPolicy: .bufferingNewest(100))
  }
  func append(_ buffer: AVAudioPCMBuffer) {
    let format = converter.outputFormat
    let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate)) + 64
    guard let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
    var received = false
    var error: NSError?
    let result = converter.convert(to: converted, error: &error) { _, status in
      if received { status.pointee = .noDataNow; return nil }
      received = true
      status.pointee = .haveData
      return buffer
    }
    if result != .error && converted.frameLength > 0 { sink.yield(AnalyzerInput(buffer: converted)) }
  }
}

#if DEBUG
extension Voice {
  // No microphone, recording or user text. Exercise the installed Tamil recognizer.
  static func checkTamilAudio() async -> Bool {
    guard let locale = await Diagnostics.tamilLocale(),
      let voice = preferredVoice("ta-IN"), voice.language.hasPrefix("ta") else { return false }
    let module = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [])
    guard let output = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else { return false }
    let analyzer = SpeechAnalyzer(modules: [module])
    let synth = AVSpeechSynthesizer()
    let phrase = AVSpeechUtterance(string: "என் பெயர் என்ன")
    phrase.voice = voice
    let (stream, sink) = AsyncStream<AnalyzerInput>.makeStream()
    do {
      try await analyzer.start(inputSequence: stream)
      let reader = Task {
        var text = ""
        do {
          for try await result in module.results where result.isFinal { text += String(result.text.characters) }
        } catch { return false }
        return text.contains("என்") && (text.contains("பெயர்") || text.contains("பேர்"))
      }
      let producer = TamilSample(output: output, sink: sink)
      synth.write(phrase) { producer.receive($0) }
      await producer.done()
      try await analyzer.finalizeAndFinishThroughEndOfInput()
      return await reader.value
    } catch { return false }
  }
}
private final class TamilSample: @unchecked Sendable {
  let output: AVAudioFormat
  let sink: AsyncStream<AnalyzerInput>.Continuation
  private var input: TamilInput?
  let completion = AsyncStream<Void>.makeStream()
  init(output: AVAudioFormat, sink: AsyncStream<AnalyzerInput>.Continuation) {
    self.output = output
    self.sink = sink
  }
  func receive(_ buffer: AVAudioBuffer) {
    guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else {
      if let input { input.sink.finish() }
      else { sink.finish(); completion.continuation.finish() }
      return
    }
    if input == nil {
      input = TamilInput(pcm.format, output)
      if let input {
        Task {
          for await chunk in input.stream { sink.yield(chunk) }
          sink.finish()
          completion.continuation.finish()
        }
      }
    }
    input?.append(pcm)
  }
  func done() async { for await _ in completion.stream {} }
}
#endif
