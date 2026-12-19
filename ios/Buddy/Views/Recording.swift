import SwiftUI
import AVFoundation
import Speech

final class SpeechFeed: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
  let request = SFSpeechAudioBufferRecognitionRequest()
  func captureOutput(_ output:AVCaptureOutput,didOutput sampleBuffer:CMSampleBuffer,from connection:AVCaptureConnection) {
    request.appendAudioSampleBuffer(sampleBuffer)
  }
}

@MainActor final class Recording: NSObject,ObservableObject,AVCaptureFileOutputRecordingDelegate {
  @Published var status = "Preparing camera…"
  @Published var running = false
  @Published var elapsed = 0
  @Published var heard = ""
  @Published var finishing = false
  let session = AVCaptureSession()
  private let movie = AVCaptureMovieFileOutput()
  private let feed = SpeechFeed()
  private var recognizer:SFSpeechRecognizer?
  private var task:SFSpeechRecognitionTask?
  private var timer:Task<Void,Never>?
  private var cancelled = false
  private var started = false
  private var speechFinished = false
  private var completion:((URL,String)->Void)?

  func start(locale:String,done:@escaping(URL,String)->Void) async {
    guard !started else { return }
    started = true
    guard await AVCaptureDevice.requestAccess(for:.video), await AVCaptureDevice.requestAccess(for:.audio) else {
      status = "Allow camera and microphone in Settings."
      return
    }
    let auth = await withCheckedContinuation { resume in
      SFSpeechRecognizer.requestAuthorization { resume.resume(returning:$0) }
    }
    guard !cancelled else { return }
    do {
      session.sessionPreset = .hd1280x720
      for kind in [AVMediaType.video,.audio] {
        guard let device = AVCaptureDevice.default(for:kind) else { throw DiaryError.invalidMedia }
        let input = try AVCaptureDeviceInput(device:device)
        guard session.canAddInput(input) else { throw DiaryError.invalidMedia }
        session.addInput(input)
      }
      guard session.canAddOutput(movie) else { throw DiaryError.invalidMedia }
      session.addOutput(movie)
      movie.maxRecordedDuration = CMTime(seconds:60,preferredTimescale:600)
      if let connection = movie.connection(with:.video), connection.isVideoRotationAngleSupported(90) {
        connection.videoRotationAngle = 90
      }
      let audio = AVCaptureAudioDataOutput()
      status = "Use Stop to finish"
      if auth == .authorized, let local = Diagnostics.recognizer(locale), session.canAddOutput(audio) {
        recognizer = local
        session.addOutput(audio)
        feed.request.contextualStrings = Voice.opticalHints(locale)
        feed.request.taskHint = .dictation
        feed.request.requiresOnDeviceRecognition = true
        feed.request.shouldReportPartialResults = true
        audio.setSampleBufferDelegate(feed,queue:DispatchQueue(label:"buddy.movie.speech"))
        task = local.recognitionTask(with:feed.request) { [weak self] result,error in
          Task { @MainActor in
            guard let self, !self.cancelled else { return }
            if let result {
              let words = result.bestTranscription.formattedString
              self.heard = words
              if RecordingWords.stop(words) && self.running { self.stop() }
            }
            if result?.isFinal == true || error != nil { self.speechFinished = true }
            if error != nil && !self.finishing { self.status = "Speech paused. Tap Stop." }
          }
        }
        status = "Say Stop or tap Stop"
      }
      completion = done
      let session = session
      await Task.detached { session.startRunning() }.value
      guard !cancelled, session.isRunning else { shutdown(); return }
      let url = FileManager.default.temporaryDirectory.appendingPathComponent("BuddyRecording-\(UUID()).mov")
      movie.startRecording(to:url,recordingDelegate:self)
      running = true
      timer = Task {
        while !Task.isCancelled && running {
          try? await Task.sleep(for:.seconds(1))
          guard !Task.isCancelled else { break }
          elapsed += 1
          if elapsed >= 60 { stop() }
        }
      }
    } catch { status = "Camera unavailable. Cancel and retry."; shutdown() }
  }
  func stop() {
    guard running else { return }
    running = false
    finishing = true
    timer?.cancel()
    status = "Preparing report…"
    movie.stopRecording()
  }
  func shutdown() {
    cancelled = true
    timer?.cancel()
    if movie.isRecording { movie.stopRecording() }
    task?.cancel()
    let session = session
    Task.detached { if session.isRunning { session.stopRunning() } }
  }
  nonisolated func fileOutput(_ output:AVCaptureFileOutput,didFinishRecordingTo url:URL,from connections:[AVCaptureConnection],error:Error?) {
    let success = error == nil || (error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool == true
    Task { @MainActor in
      self.running = false
      self.finishing = true
      self.timer?.cancel()
      self.feed.request.endAudio()
      for _ in 0..<25 {
        if self.task == nil || self.speechFinished || self.cancelled { break }
        try? await Task.sleep(for:.milliseconds(100))
      }
      guard !self.cancelled,success else {
        try? FileManager.default.removeItem(at:url)
        self.status = "Recording failed. Cancel and retry."
        self.finishing = false
        self.shutdown()
        return
      }
      self.completion?(url,RecordingWords.note(self.heard))
      self.shutdown()
    }
  }
}

private final class PreviewSurface:UIView {
  override class var layerClass:AnyClass { AVCaptureVideoPreviewLayer.self }
}
private struct RecordingPreview:UIViewRepresentable {
  let session:AVCaptureSession
  func makeUIView(context:Context) -> PreviewSurface {
    let view = PreviewSurface()
    let preview = view.layer as! AVCaptureVideoPreviewLayer
    preview.videoGravity = .resizeAspectFill
    preview.session = session
    return view
  }
  func updateUIView(_ view:PreviewSurface,context:Context) {}
}

struct RecordingScreen:View {
  let locale:String
  let done:(URL,String)->Void
  let cancel:()->Void
  @StateObject private var recorder = Recording()
  @Environment(\.scenePhase) private var phase
  var body: some View {
    VStack {
      RecordingPreview(session:recorder.session)
      Text("Video + audio · \(recorder.elapsed) / 60 s").font(.headline)
      Text(recorder.status)
      HStack {
        Button("Cancel") { recorder.shutdown(); cancel() }
        Button("Stop",role:.destructive) { recorder.stop() }.disabled(!recorder.running)
      }.buttonStyle(.borderedProminent)
    }.padding().interactiveDismissDisabled()
    .task { await recorder.start(locale:locale,done:done) }
    .onDisappear { recorder.shutdown() }
    .onChange(of:phase) { _,next in if next == .background { recorder.stop() } }
  }
}
