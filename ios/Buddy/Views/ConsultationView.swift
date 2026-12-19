import ARKit
import SwiftUI
import UniformTypeIdentifiers

struct ConsultationView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var phase
  @ObservedObject var voice: Voice
  let locale: String
  let store: DiaryStore
  let saved: (DiaryEntry) -> Void
  @State private var moments: [ReportMoment] = []
  @State private var images: [UUID: Data] = [:]
  @State private var photo = false
  @State private var photoAdded = false
  @State private var completed: DiaryEntry?
  @State private var confirmCancel = false
  @AppStorage("buddy.reviewSpeech") private var reviewSpeech = false
  @State private var pendingSpeech: String?
  @State private var prompt = ""
  @State private var typed = ""
  @State private var correction: ReportMoment?
  @State private var started = false
  @State private var active = true
  @State private var resume: Task<Void, Never>?
  @FocusState private var editing: Bool

  private var tamil: Bool { locale.hasPrefix("ta") }
  private var hindi: Bool { locale.hasPrefix("hi") }
  private var listeningAllowed: Bool {
    pendingSpeech == nil && correction == nil && active && phase == .active && !editing && completed == nil && !photo && !confirmCancel
  }

  var body: some View {
    NavigationStack {
      if let completed {
        DiaryDetail(item: completed, store: store).toolbar { Button("Done") { dismiss() } }
      } else {
        VStack(spacing: 12) {
          Text(prompt).font(.headline).frame(maxWidth: .infinity, alignment: .leading)
          Label(voice.recognitionLocale.isEmpty ? voice.status : voice.status + " · " + voice.recognitionLocale, systemImage: voice.listening ? "waveform" : "mic")
            .foregroundStyle(.secondary).font(.subheadline)
          Toggle("Confirm speech in noisy places", isOn: $reviewSpeech)
            .font(.subheadline)
          if voice.listening && !voice.waitingForWake {
            Button(tamil ? "பேசி முடித்தேன்" : hindi ? "बोलना पूरा हुआ" : "Finish speaking") {
              voice.commit()
            }.buttonStyle(.bordered)
          }
          ScrollViewReader { proxy in
            List(moments) { moment in
              VStack(alignment: .leading, spacing: 5) {
                if let data = images[moment.id], let image = UIImage(data: data) {
                  Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 175)
                }
                HStack {
                  Text(moment.caption)
                  if !moment.isPhoto {
                    Spacer()
                    Button("Edit") {
                      silence()
                      correction = moment
                    }.buttonStyle(.borderless)
                  }
                }
                Text(moment.date, style: .time).font(.caption).foregroundStyle(.secondary)
              }.id(moment.id)
            }.listStyle(.plain)
              .onChange(of: moments.count) { _, _ in
                if let last = moments.last { proxy.scrollTo(last.id, anchor: .bottom) }
              }
          }
          if let last = liveReview.observations.last {
            photoFeedback(last)
          }
          HStack {
            TextField("Add a note", text: $typed).focused($editing).onSubmit(addTyped)
            Button("Add", action: addTyped).disabled(typed.isEmpty)
          }.textFieldStyle(.roundedBorder)
          HStack {
            Button("Photo", systemImage: "camera") { receive("take a photo") }
            Button(active ? "Pause" : "Resume", systemImage: active ? "pause" : "mic") {
              active.toggle()
              if active {
                editing = false
                listen()
              } else {
                silence()
              }
            }
            Button("Undo") { receive("undo") }.disabled(moments.isEmpty)
          }.buttonStyle(.bordered)
          Button("End report") { receive("end report") }
            .buttonStyle(.borderedProminent).controlSize(.large)
        }.padding().navigationTitle("New report").navigationBarTitleDisplayMode(.inline)
          .toolbar {
            ToolbarItem(placement: .cancellationAction) {
              Button("Cancel") {
                silence()
                confirmCancel = true
              }
            }
          }
      }
    }
    .interactiveDismissDisabled(completed == nil)
    .sheet(item: $correction, onDismiss: { if listeningAllowed { listen() } }) { original in
      ReportNoteEditor(original: original) { updated in
        if let index = moments.firstIndex(where: { $0.id == updated.id }) {
          moments[index] = updated
          prompt = hindi ? "नोट बदल दिया गया।" : "Note corrected. Continue or say end report."
        }
      }
    }
    .alert("Use this speech?", isPresented: Binding(
      get: { pendingSpeech != nil },
      set: { if !$0 { pendingSpeech = nil } }
    ), presenting: pendingSpeech) { words in
      Button("Use") {
        pendingSpeech = nil
        receive(words)
      }
      Button("Discard", role: .cancel) {
        pendingSpeech = nil
        listen()
      }
    } message: { words in
      Text(verbatim: words)
    }
    .confirmationDialog(
      "Discard this report?", isPresented: $confirmCancel, titleVisibility: .visible
    ) {
      Button("Discard", role: .destructive) {
        active = false
        dismiss()
      }
      Button("Keep editing", role: .cancel) {}
    }
    .onChange(of: confirmCancel) { _, shown in if !shown && active { listen() } }
    .onChange(of: editing) { _, value in if value { silence() } else if !photo { listen() } }
    .onChange(of: phase) { _, value in
      if value == .background {
        active = false
        pendingSpeech = nil
        silence()
      }
    }
    .onChange(of: voice.status) { _, value in
      if value == "Ready" && listeningAllowed { listen() }
      if value == "Recognition stopped. Please repeat.", listeningAllowed {
        ask(tamil ? "மீண்டும் சொல்லுங்கள்." : hindi ? "ठीक से सुनाई नहीं दिया। फिर से बोलें।" : "I missed that. Could you repeat it?")
        return
      }
      if value.contains("unavailable") || value.contains("Settings") || value.contains("stopped") {
        active = false
      }
    }
    .task {
      guard !started else { return }
      started = true
      ask(
        tamil ? "அறிக்கையைத் தொடங்கிவிட்டேன். என்ன பார்க்க சிரமமாக இருக்கிறது? படம் எடுக்க, படம் எடு என்று சொல்லுங்கள்." : hindi
          ? "रिपोर्ट शुरू हो गई। क्या देखने में दिक्कत हुई? फोटो लेने के लिए फोटो लो बोलें।"
          : "Report started. What’s hard to see?"
      )
    }
    .onDisappear { silence() }
    .sheet(
      isPresented: $photo,
      onDismiss: {
        if photoAdded {
          photoAdded = false
          let repeatPhoto = moments.filter(\.isPhoto).count > 1
          let distance = moments.last?.cm
          let english = distance.map { "About \($0) centimetres. " } ?? "Distance unavailable. "
          let hindiDistance = distance.map { "लगभग \($0) सेंटीमीटर। " } ?? "दूरी नहीं मिली। "
          let tamilDistance = distance.map { "சுமார் \($0) சென்டிமீட்டர். " } ?? "தூரம் தெரியவில்லை. "
          ask(tamil ? tamilDistance + (repeatPhoto ? "அதே பொருள் என்றால், அதே பொருள் என்று சொல்லுங்கள். " : "") + "தெளிவா தெரியுதா, மங்கலா தெரியுதா?" : hindi
            ? hindiDistance + (repeatPhoto ? "अगर वही चीज़ है तो पहले वही चीज़ बोलें। " : "") + "साफ़ है या धुंधला है?"
            : english + (repeatPhoto ? "If it’s the same target, say same target, then clear or blurry." : "Clear or blurry?"))
        } else {
          listen()
        }
      }
    ) {
      if ARWorldTrackingConfiguration.isSupported
        && UIImagePickerController.isSourceTypeAvailable(.camera)
      {
        SceneCamera(automatic: true, finish: addPhoto)
      } else {
        Camera(
          source: UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
        ) { image in
          addPhoto(image, nil)
        }
      }
    }
  }

  private var liveReview: OpticalReview { OpticalReview(moments) }

  @ViewBuilder private func photoFeedback(_ last: OpticalReview.Observation) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(last.line).font(.footnote.bold())
      if let question = liveReview.nextPrompt {
        Text(question).font(.caption).foregroundStyle(.secondary)
      } else if let comparison = liveReview.comparisons.last,
        comparison.hasPrefix("Photos \(last.number - 1)–\(last.number),") {
        Text(comparison).font(.caption)
      }
      HStack {
        if last.rating == nil {
          Button("Clear") { receive("Clear") }
          Button("Blurry") { receive("Blurry") }
          Button("Unsure") { receive("Unsure") }
        }
        if last.number > 1 && !last.sameTarget && !last.conflicting {
          Button("Same target") { receive("Same target") }
        }
      }.buttonStyle(.bordered).controlSize(.small)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  private func silence() {
    resume?.cancel()
    voice.cancel()
  }
  private func listen() {
    resume?.cancel()
    guard listeningAllowed else { return }
    resume = Task {
      try? await Task.sleep(for: .milliseconds(150))
      guard !Task.isCancelled, listeningAllowed, voice.status == "Ready" else { return }
      await voice.listen(locale: locale, timed: true) { words in
        handleSpeech(words)
      }
    }
  }
  private func ask(_ question: String) {
    prompt = question
    guard listeningAllowed else { return }
    voice.speak(
      question, locale: locale,
      thenListen: { words in
        handleSpeech(words)
      })
  }
  private func addPhoto(_ image: UIImage?, _ cm: Int?) {
    defer { photo = false }
    guard let image, let data = try? DiaryMedia.image(image).photo else { return }
    let item = ReportMoment(cm: cm)
    images[item.id] = data
    moments.append(item)
    photoAdded = true
  }
  private func addTyped() {
    let input = typed
    typed = ""
    editing = false
    receive(input)
  }
  private func handleSpeech(_ words: String) {
    guard listeningAllowed else { return }
    if reviewSpeech && !DiaryStore.sensitive(words) {
      pendingSpeech = words
      silence()
    } else {
      receive(words)
    }
  }
  private func receive(_ input: String) {
    guard completed == nil, !photo else { return }
    silence()
    let turn = ReportIntent.splitTurn(input)
    if let note = turn.note { moments.append(ReportMoment(words:note)) }
    switch turn.action {
    case .start: ask(tamil ? "அறிக்கை ஏற்கனவே தொடங்கிவிட்டது." : "Your report is already open. What should I add?")
    case .blocked: ask(tamil ? "ரகசியத் தகவலைப் பதிவு செய்யவில்லை." : "I skipped that. Please leave out private codes and passwords.")
    case .undo:
      if let removed = moments.popLast() { images.removeValue(forKey: removed.id) }
      ask(tamil ? "வேறு என்ன சேர்க்க வேண்டும்?" : "What would you like to add?")
    case .photo:
      editing = false
      photo = true
    case .note(let text):
      moments.append(ReportMoment(words: text))
      if let latest = liveReview.observations.last, latest.rating == nil,
        moments.dropLast().last?.isPhoto == true {
        ask(tamil ? "தெளிவா தெரியுதா, மங்கலா தெரியுதா?" : hindi ? "आपकी बात लिख ली। साफ़ है या धुंधला है?" :
          "I saved your note. Would you say clear, blurry or unsure?")
      } else if moments.dropLast().last?.isPhoto == true,
        moments.filter(\.isPhoto).count == 1 {
        ask(tamil ? "அதே பொருளை வேறு தூரத்திலிருந்து பாருங்கள். இன்னொரு படம் எடு அல்லது ரிப்போர்ட் முடி என்று சொல்லுங்கள்." : hindi ? "उसी चीज़ को दूसरी दूरी से देखें और फोटो लो बोलें।" :
          "Change distance, then say take another photo.")
      } else if moments.count == 1 {
        ask(
          tamil ? "படம் எடுக்க, படம் எடு என்று சொல்லுங்கள்." : hindi
            ? "क्या आप इसकी फोटो लेना चाहेंगे? फोटो लो बोलें या और बताएं।"
            : "Say take a photo, or keep talking.")
      } else {
        prompt =
          tamil ? "படம் எடு அல்லது ரிப்போர்ட் முடி என்று சொல்லுங்கள்." : hindi
          ? "और बताएं, फोटो लो या रिपोर्ट बंद करो बोलें।" : "Keep talking, say “take a photo” or “end report”."
        listen()
      }
    case .end:
      guard !moments.isEmpty else {
        ask(tamil ? "அறிக்கை காலியாக உள்ளது. என்ன சேர்க்க வேண்டும்?" : "Your report is empty. What should I include?")
        return
      }
      do {
        let entry = try store.finishReport(moments, images: images)
        completed = entry
        active = false
        saved(entry)
        images.removeAll()
        voice.speak(
          tamil ? "அறிக்கை தயார். பகிரும் முன் சரிபார்க்கவும்." : hindi
            ? "रिपोर्ट तैयार है। शेयर करने से पहले जाँच लें।"
            : "Report ready. Review before sharing.",
          locale: locale)
      } catch {
        prompt = "Could not save. Your notes are still here. Check storage and try again."
        active = false
      }
    }
  }
}

private struct ReportNoteEditor: View {
  @Environment(\.dismiss) private var dismiss
  let original: ReportMoment
  let save: (ReportMoment) -> Void
  @State private var text = ""
  @State private var invalid = false

  var body: some View {
    NavigationStack {
      Form {
        TextField("Correct note", text: $text, axis: .vertical).lineLimit(3...7)
        if invalid { Text("Enter up to 500 characters without private codes.").foregroundStyle(.red) }
        Text("This changes the note at its original time. Edits never run voice commands.")
      }.navigationTitle("Correct note").navigationBarTitleDisplayMode(.inline)
        .onAppear { text = original.words ?? "" }
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) {
            Button("Save") {
              var updated = original
              guard updated.correct(text) else { invalid = true; return }
              save(updated)
              dismiss()
            }
          }
        }
    }.presentationDetents([.medium, .large])
  }
}

struct ReportPDF: FileDocument {
  static let readableContentTypes: [UTType] = [.pdf]
  let data: Data
  init(configuration: ReadConfiguration) throws {
    guard let bytes = configuration.file.regularFileContents else {
      throw CocoaError(.fileReadCorruptFile)
    }
    data = bytes
  }
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: data)
  }
  init(entry: DiaryEntry, store: DiaryStore, prescription: Prescription? = nil, scenes: [UUID: SceneEvidence] = [:]) throws {
    let bounds = CGRect(x: 0, y: 0, width: 595, height: 842)
    var missing = false
    data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
      var y: CGFloat = 0
      func line(_ text: String, _ size: CGFloat, _ bold: Bool = false) {
        let font = bold ? UIFont.boldSystemFont(ofSize: size) : UIFont.systemFont(ofSize: size)
        (text as NSString).draw(
          at: CGPoint(x: 36, y: y), withAttributes: [.font: font, .foregroundColor: UIColor.black])
        y += font.lineHeight + 6
      }
      func page() {
        context.beginPage()
        y = 36
        line("Buddy Vision   /   Consultation report", 21, true)
        line(entry.date.formatted(), 11)
        line("Wearer’s account · Distances are estimates from the camera.", 11)
        y += 14
      }
      func paragraph(_ value: String) {
        let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 13), .foregroundColor: UIColor.black]
        let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let height = ceil((value as NSString).boundingRect(with: CGSize(width: 523, height: 800), options: options, attributes: attrs, context: nil).height)
        if y + height > 800 { page() }
        (value as NSString).draw(with: CGRect(x: 36, y: y, width: 523, height: height), options: options, attributes: attrs, context: nil)
        y += height + 9
      }
      page()
      let review = OpticalReview(entry.moments ?? [], prescription: prescription, scenes: scenes)
      line("Optometrist review", 17, true)
      if let note = review.taskNote {
        paragraph("Opening note · " + String(note.prefix(220)) + (note.count > 220 ? "…" : ""))
      }
      for row in review.observations { paragraph(row.line) }
      for finding in review.comparisons { paragraph(finding) }
      if y > 710 { page() }
      line("What this means", 15, true)
      for reason in review.explanation { paragraph(reason) }
      if y > 710 { page() }
      line("Suggested checks", 15, true)
      for task in review.recommendations { paragraph("• " + task) }
      paragraph(OpticalReview.limitation)
      if y > 400 { page() }
      line("Photos and notes", 15, true)
      var photoNumber = 0
      for item in entry.moments ?? [] {
        if y > (item.isPhoto ? 440 : 730) { page() }
        line(item.date.formatted(date: .omitted, time: .standard), 11, true)
        if item.isPhoto {
          guard let image = UIImage(contentsOfFile: store.reportPhoto(entry, item).path) else {
            missing = true
            continue
          }
          let scale = min(520 / image.size.width, 285 / image.size.height)
          let height = image.size.height * scale
          image.draw(in: CGRect(x: 36, y: y, width: image.size.width * scale, height: height))
          y += height + 6
          photoNumber += 1
          line("Photo \(photoNumber) · " + (item.cm.map { "≈\($0) cm from camera" } ?? "Unmeasured"), 13)
        } else {
          let text = NSAttributedString(
            string: item.caption,
            attributes: [.font: UIFont.systemFont(ofSize: 15), .foregroundColor: UIColor.black])
          let storage = NSTextStorage(attributedString: text)
          let layout = NSLayoutManager()
          storage.addLayoutManager(layout)
          var index = 0
          while index < text.length {
            if y > 744 { page() }
            let container = NSTextContainer(size: CGSize(width: 523, height: 800 - y))
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            let range = layout.glyphRange(for: container)
            guard range.length > 0 else {
              missing = true
              break
            }
            layout.drawGlyphs(forGlyphRange: range, at: CGPoint(x: 36, y: y))
            index = NSMaxRange(layout.characterRange(forGlyphRange:range,actualGlyphRange:nil))
            y += layout.usedRect(for: container).height
          }
        }
        y += 18
      }
      if let prescription {
        for (index, bytes) in prescription.pages.enumerated() {
          guard let image = UIImage(data: bytes) else { missing = true; continue }
          page()
          line("Wearer-supplied prescription  ·  Page \(index + 1) of \(prescription.pages.count)", 15, true)
          paragraph("Check values against the original. Buddy has not interpreted the document.")
          let scale = min(523 / image.size.width, (802 - y) / image.size.height)
          image.draw(in: CGRect(x: 36, y: y, width: image.size.width * scale, height: image.size.height * scale))
        }
      }
    }
    if missing { throw DiaryError.invalidMedia }
  }
}
