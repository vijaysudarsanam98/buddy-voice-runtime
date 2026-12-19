import ARKit
import AVKit
import SwiftUI
import UniformTypeIdentifiers
import Vision

struct DiaryMedia {
  let photo: Data
  let clip: URL?
  let captured = Date()
  var comparison:Comparison?
  var second:Data?
  var transcript:String?
  var cameraCM:Int?

  static func image(_ image: UIImage) throws -> DiaryMedia {
    let scale = min(1, 1800 / max(image.size.width, image.size.height, 1))
    let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
    guard size.width > 0, size.height > 0 else { throw DiaryError.invalidMedia }
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let data = UIGraphicsImageRenderer(size: size, format: format).jpegData(
      withCompressionQuality: 0.87
    ) { _ in
      image.draw(in: CGRect(origin: .zero, size: size))
    }
    return DiaryMedia(photo: data, clip: nil)
  }

  static func movie(_ input: URL) async throws -> DiaryMedia {
    let asset = AVURLAsset(url: input)
    let duration = try await asset.load(.duration)
    let generator = AVAssetImageGenerator(asset:asset)
    generator.appliesPreferredTrackTransform = true
    let (still,_) = try await generator.image(at:CMTimeMultiplyByFloat64(duration,multiplier:0.5))
    let thumbnail = try image(UIImage(cgImage:still))
    return DiaryMedia(photo:thumbnail.photo,clip:input)
  }
  func discard() {
    if let clip { try? FileManager.default.removeItem(at: clip) }
  }
}

enum TextReader {
  static func read(_ photo: Data) async -> String {
    await Task.detached {
      let request = VNRecognizeTextRequest()
      request.recognitionLevel = .accurate
      request.automaticallyDetectsLanguage = true
      do {
        try VNImageRequestHandler(data: photo).perform([request])
        let lines = request.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
        let text = lines.joined(separator: "\n")
        guard !text.isEmpty else { return "No readable text found." }
        guard !DiaryStore.sensitive(text) else {
          return "This may contain private details. I’ve skipped reading it."
        }
        return "Text in the image. " + text.prefix(1200)
      } catch { return "Unable to read the image." }
    }.value
  }
}

private struct DiaryPicker: UIViewControllerRepresentable {
  let automatic: Bool
  let finish: (UIImage?, URL?) -> Void
  func makeCoordinator() -> Coordinator { Coordinator(self) }
  func makeUIViewController(context: Context) -> UIImagePickerController {
    let picker = UIImagePickerController()
    picker.sourceType =
      UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
    picker.mediaTypes = [UTType.image.identifier]
    picker.delegate = context.coordinator
    if automatic && picker.sourceType == .camera {
      picker.showsCameraControls = false
      picker.cameraFlashMode = .off
      context.coordinator.startCountdown(picker)
    }
    return picker
  }
  func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}
  static func dismantleUIViewController(
    _ controller: UIImagePickerController, coordinator: Coordinator
  ) {
    coordinator.countdown?.cancel()
  }
  @MainActor
  final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate
  {
    var countdown: Task<Void, Never>?
    private var completed = false
    let parent: DiaryPicker

    func finish(_ image: UIImage?, _ url: URL?) {
      guard !completed else { return }
      completed = true
      countdown?.cancel()
      parent.finish(image, url)
    }

    func startCountdown(_ picker: UIImagePickerController) {
      let overlay = UIView(frame: picker.view.bounds)
      overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      let status = UILabel()
      status.font = .preferredFont(forTextStyle: .title2)
      status.textColor = .white
      status.backgroundColor = .black.withAlphaComponent(0.75)
      status.textAlignment = .center
      status.numberOfLines = 2
      let cancel = UIButton(
        configuration: .filled(),
        primaryAction: UIAction(title: "Cancel") { [weak self] _ in
          self?.finish(nil, nil)
        })
      for view in [status, cancel] {
        overlay.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
      }
      NSLayoutConstraint.activate([
        status.topAnchor.constraint(equalTo: overlay.safeAreaLayoutGuide.topAnchor, constant: 30),
        status.leadingAnchor.constraint(equalTo: overlay.leadingAnchor),
        status.trailingAnchor.constraint(equalTo: overlay.trailingAnchor),
        status.heightAnchor.constraint(greaterThanOrEqualToConstant: 60),
        cancel.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
        cancel.bottomAnchor.constraint(
          equalTo: overlay.safeAreaLayoutGuide.bottomAnchor, constant: -35),
      ])
      picker.cameraOverlayView = overlay
      countdown = Task { [weak self, weak picker] in
        guard let self, let picker else { return }
        do {
          for _ in 0..<50 where overlay.window == nil {
            try await Task.sleep(for: .milliseconds(100))
          }
          for seconds in (1...3).reversed() {
            guard overlay.window != nil, UIApplication.shared.applicationState == .active else {
              finish(nil, nil)
              return
            }
            status.text = "Photo" + " in " + String(seconds)
            try await Task.sleep(for: .seconds(1))
          }
          guard !completed, overlay.window != nil, UIApplication.shared.applicationState == .active
          else {
            finish(nil, nil)
            return
          }
          status.text = "Taking photo…"
          picker.takePicture()
          try await Task.sleep(for:.seconds(6))
          if !completed {
            status.text = "Camera unavailable. Cancel and try again."
          }
        } catch { return }
      }
    }
    init(_ parent: DiaryPicker) { self.parent = parent }
    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
      finish(nil, nil)
    }
    func imagePickerController(
      _ picker: UIImagePickerController,
      didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
    ) {
      finish(info[.originalImage] as? UIImage, info[.mediaURL] as? URL)
    }
  }
}

struct DiaryCapture: View {
  @Environment(\.dismiss) private var dismiss
  @ObservedObject var voice: Voice
  let locale: String
  let automatic: SpokenCapture.Kind?
  let conversational: Bool
  @Environment(\.scenePhase) private var scenePhase
  @State private var prompt = ""
  @State private var reviewReady = false
  @State private var committed = false
  let save: (String, Activity, DiaryMedia) throws -> Void
  @State var note: String
  @State private var activity = Activity.other
  @State private var manual = false
  @State private var media: DiaryMedia?
  @State private var recording = false
  @State private var transcript = ""
  @State private var capturedDistance:Int?
  @State private var distance:Int?
  @State private var first:DiaryMedia?
  @State private var firstSample:ViewingSample?
  @State private var comparing = false
  @State private var ratingStep = false
  @State private var pendingSecond = false
  @State private var countdownRequested = false
  @State private var started = false
  @State private var picking = false
  @State private var working = false
  @State private var message = ""
  @State private var readTask: Task<Void, Never>?
  @State private var player: AVPlayer?

  var body: some View {
    NavigationStack {
      Form {
        if conversational || comparing {
          Section {
            Text(prompt.isEmpty ? "Getting ready…" : prompt).font(.headline)
            HStack {
              Text(voice.status).font(.caption).foregroundStyle(.secondary)
              Spacer()
              Button(voice.listening ? "Finish" : "Ask again") {
                if voice.listening { voice.commit() } else if ratingStep { askRating() } else if pendingSecond { requestSecond() } else { ask(nextStep) }
              }.disabled(working)
            }
          }
        }
        Section {
          if let player {
            VideoPlayer(player: player).frame(height: 200)
          } else if let media, let image = UIImage(data: media.photo) {
            Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 220)
          }
          HStack {
            Button("Photo", systemImage: "camera") { choose(false) }
            Spacer()
            Button("60s video + audio", systemImage: "video") { choose(true) }
          }.buttonStyle(.bordered)
          if let media, media.clip == nil {
            if let pair = media.comparison { Text(pair.summary) }
            else if ratingStep {
              Text(distance.map { "Approx. \($0) cm from camera" } ?? "Distance unknown")
              ForEach(first == nil ? [Clarity.blurry,.clear,.unsure] : [.clearer,.same,.worse,.clear,.blurry,.unsure], id:\.self) { rating in
                Button(rating.rawValue) { rate(rating) }
              }
            } else if pendingSecond {
              Button("Take second photo") { choose(false) }
            } else {
              Button("Compare distances") { beginComparison() }
            }
          }
          if let media, media.clip != nil {
            Text("Report for your optometrist").font(.headline)
            Text(media.transcript ?? "No transcript available. Add a description below.")
          }
          if working { ProgressView("Preparing capture") }
          if let media {
            Button("Read visible text aloud", systemImage: "speaker.wave.2") {
              stop()
              readTask = Task {
                let text = await TextReader.read(media.photo)
                guard !Task.isCancelled else { return }
                if conversational {
                  ask(nextStep, reading: text + ". ")
                } else {
                  voice.speak(text, locale: locale)
                }
              }
            }
          }
        } footer: {
          Text(
            "Film only with permission. Clips include sound. Center the real object and move slightly to estimate distance."
          )
        }
        Section("What was difficult to see?") {
          TextField("Describe the moment", text: $note, axis: .vertical).lineLimit(2...5)
          Button(voice.listening ? "Finish" : "Describe by voice", systemImage: "mic") {
            if voice.listening {
              voice.commit()
            } else {
              if conversational {
                ask(.describe)
              } else {
                stop()
                Task { await voice.listen(locale: locale) { note = $0 } }
              }
            }
          }
          if !conversational { Text(voice.status).font(.caption).foregroundStyle(.secondary) }
          Picker(
            "Activity",
            selection: Binding(
              get: { activity },
              set: {
                activity = $0
                manual = true
              })
          ) {
            ForEach(Activity.allCases, id: \.self) { Text($0.rawValue).tag($0) }
          }
          if note.count > 500 {
            Text("Shorten your note to 500 characters.")
          } else if DiaryStore.sensitive(note) {
            Text("Remove sensitive details before saving.")
          }
        }
        if !message.isEmpty { Text(message).foregroundStyle(.red) }
        Section {
          Button("Save on this phone") {
            commitEntry()
          }.disabled(
            media == nil || working || committed || ratingStep || pendingSecond
              || note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || note.count > 500
              || DiaryStore.sensitive(note))
        }
      }.navigationTitle("Log a difficulty")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { dismiss() }.disabled(working)
          }
        }
        .onChange(of: note, initial: true) { _, value in
          if !manual { activity = Activity.suggest(value) }
        }
        .sheet(
          isPresented: $picking,
          onDismiss: {
            if reviewReady && comparing {
              reviewReady = false
              ratingStep = true
              askRating()
            } else if conversational && reviewReady {
              reviewReady = false
              ask(nextStep)
            }
          }
        ) {
          if ARWorldTrackingConfiguration.isSupported && UIImagePickerController.isSourceTypeAvailable(.camera) {
            SceneCamera(automatic:countdownRequested) { image,cm in
              capturedDistance = cm
              prepare(image,nil)
            }
          } else {
            DiaryPicker(automatic:countdownRequested) { image,url in
              capturedDistance = nil
              prepare(image,url)
            }.interactiveDismissDisabled(working)
          }
        }
    }
    .fullScreenCover(isPresented:$recording,onDismiss:{
      if reviewReady && conversational { reviewReady = false; ask(nextStep) }
    }) {
      RecordingScreen(locale:locale,done:{ url,words in
        transcript = words
        prepare(nil,url)
      },cancel:{recording = false})
    }
    .task {
      guard !started else { return }
      started = true
      if let automatic { await autoCapture(automatic) }
      else if conversational && DiaryDialogue.interpret(note,at:.choose) == .compare {
        beginComparison()
      } else if conversational { ask(.choose) }
    }
    .onChange(of: scenePhase) { _, phase in
      if phase == .background { stop() }
    }
    .interactiveDismissDisabled(working)
    .onDisappear {
      stop()
      if !picking && !recording { media?.discard() }
    }
  }

  func autoCapture(_ automatic: SpokenCapture.Kind) async {
    Diagnostics.shared.add(.cameraRequested)
    stop()
    guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
      message = "A camera is required for voice capture. Choose a file instead."
      return
    }
    working = true
    defer { working = false }
    guard await AVCaptureDevice.requestAccess(for: .video) else {
      Diagnostics.shared.add(.cameraDenied)
      message = "Allow camera access in Settings to use voice capture."
      return
    }
    guard !Task.isCancelled else { return }
    if automatic == .video { recording = true; return }
    countdownRequested = true
    picking = true
  }

  private var nextStep: DiaryDialogue.Step {
    if media == nil { return .choose }
    return note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .describe : .review
  }

  func ask(_ step: DiaryDialogue.Step, retry: Bool = false, reading: String = "") {
    guard !committed, !picking, scenePhase == .active else { return }
    readTask?.cancel()
    let hindi = locale.hasPrefix("hi")
    switch step {
    case .choose:
      prompt =
        hindi
        ? "मैं आपकी विज़न डायरी में नई एंट्री शुरू कर रही हूँ। फ़ोटो लूँ या वीडियो बनाऊँ?"
        : "I’ll start a new vision diary entry. Would you like a photo or a video with audio?"
    case .describe:
      prompt = hindi ? "आपको क्या देखने में दिक्कत हुई?" : "What was hard to see?"
    case .review:
      if media?.clip != nil {
        prompt = "Your report is ready. Say save it to keep the recording and report, or cancel."
      } else if media?.comparison != nil {
        prompt = "Your comparison is ready. Say save it or cancel."
      } else if reading.isEmpty {
        prompt =
          hindi
          ? "पढ़कर सुनाऊँ या डायरी में सेव करूँ?" : "Say compare distances, read it, or save it."
      } else {
        prompt =
          hindi ? "अब सेव करूँ? सेव करो या रुको बोलें।" : "Say save it to keep this, or cancel to discard it."
      }
    }
    if retry { prompt = (hindi ? "फिर से बताइए। " : "I missed that. ") + prompt }
    voice.speak(reading + prompt, locale: locale) { reply in
      guard !committed, !picking, scenePhase == .active else { return }
      switch DiaryDialogue.interpret(reply, at: step) {
      case .compare: beginComparison()
      case .photo: Task { await autoCapture(.photo) }
      case .video: Task { await autoCapture(.video) }
      case .cancel:
        stop()
        dismiss()
      case .save: commitEntry()
      case .describe: ask(.describe)
      case .note(let description):
        note = description
        ask(.review)
      case .read:
        guard let media else { return }
        readTask = Task {
          let text = await TextReader.read(media.photo)
          guard !Task.isCancelled else { return }
          ask(step, reading: text + ". ")
        }
      case .retry:
        Diagnostics.shared.add(.clarification)
        if !retry {
          ask(step, retry: true)
        } else {
          prompt = hindi ? "फिर से पूछने के लिए बटन दबाएँ।" : "Tap Ask again when you’re ready."
        }
      }
    }
  }

  func resetComparison() {
    first = nil
    firstSample = nil
    comparing = false
    ratingStep = false
    pendingSecond = false
  }

  func beginComparison() {
    guard media?.clip == nil else { return }
    guard media != nil else {
      prompt = "Center the object and move the phone slightly."
      Task { await autoCapture(.photo) }
      comparing = true
      return
    }
    resetComparison()
    comparing = true
    ratingStep = true
    askRating()
  }

  func askRating() {
    stop()
    let prefix = distance.map { "About \($0) centimetres. " } ?? "Distance unknown. "
    prompt = prefix + (first == nil ? "Was the text clear or blurry at this distance?" : "Which was clearer? Say first, second, same or unsure.")
    voice.speak(prompt,locale:locale) { words in
      guard let rating = Clarity.parse(words), first != nil || [.clear,.blurry,.unsure].contains(rating) else {
        prompt = "Tap a clarity rating or Ask again."
        return
      }
      rate(rating)
    }
  }

  func rate(_ rating:Clarity) {
    guard let current = media, ratingStep else { return }
    stop()
    ratingStep = false
    let sample = ViewingSample(cm:distance,rating:rating,source:"cameraMotion")
    if var original = first, let originalSample = firstSample {
      original.second = current.photo
      original.comparison = Comparison(first:originalSample,second:sample)
      media = original
      resetComparison()
      if note.isEmpty { note = "Reading distance comparison" }
      ask(.review)
    } else {
      first = current
      firstSample = sample
      pendingSecond = true
      requestSecond()
    }
  }

  func requestSecond() {
    prompt = "Change the distance. Keep the same object centered. Say capture again when ready."
    voice.speak(prompt,locale:locale) { words in
      let command = words.lowercased().trimmingCharacters(in:.punctuationCharacters.union(.whitespacesAndNewlines))
      if ["capture again","again","ready","capture","take another photo","take photo","photo","फोटो लो"].contains(command) || SpokenCapture.parse(words)?.kind == .photo {
        Task { await autoCapture(.photo) }
      } else if command == "cancel" { resetComparison(); prompt = "Comparison cancelled." }
    }
  }

  func commitEntry() {
    guard let media, !committed, !working else { return }
    stop()
    Diagnostics.shared.add(.saveRequested)
    committed = true
    do {
      try save(note, activity, media)
      Diagnostics.shared.add(.saved)
      dismiss()
    } catch {
      Diagnostics.shared.add(.saveFailed, code: (error as NSError).code)
      committed = false
      message = "Unable to save. Check your note and device storage."
    }
  }

  func stop() {
    player?.pause()
    readTask?.cancel()
    voice.cancel()
  }
  func choose(_ movie: Bool) {
    stop()
    Diagnostics.shared.add(.cameraRequested)
    countdownRequested = false
    if movie {
      resetComparison()
      recording = true
    } else {
      if !pendingSecond { resetComparison() }
      picking = true
    }
  }
  func prepare(_ image: UIImage?, _ url: URL?) {
    guard image != nil || url != nil else {
      Diagnostics.shared.add(.cameraCancelled)
      picking = false
      return
    }
    working = true
    message = ""
    Task {
      defer {
        working = false
        picking = false
        recording = false
      }
      do {
        var next: DiaryMedia
        if let url {
          do { next = try await DiaryMedia.movie(url) }
          catch { try? FileManager.default.removeItem(at:url); throw error }
          if DiaryStore.sensitive(transcript) {
            next.discard()
            message = "Sensitive speech detected. Please record again without private details."
            return
          }
          next.transcript = transcript.isEmpty ? nil : transcript
          if note.isEmpty && !transcript.isEmpty { note = String(transcript.prefix(500)) }
        } else if let image {
          next = try DiaryMedia.image(image)
          distance = capturedDistance
          next.cameraCM = capturedDistance
          pendingSecond = false
        } else {
          throw DiaryError.invalidMedia
        }
        player = next.clip.map { AVPlayer(url: $0) }
        media?.discard()
        media = next
        Diagnostics.shared.add(.mediaReady)
        reviewReady = true
      } catch {
        Diagnostics.shared.add(.mediaFailed, code: (error as NSError).code)
        message = "Capture failed. Try a photo or another clip."
      }
    }
  }
}
