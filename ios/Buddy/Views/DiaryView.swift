import PDFKit
import PhotosUI
import ImageIO
import AVKit
import SwiftUI

struct DiaryView: View {
  let items: [DiaryEntry]
  let store: DiaryStore
  let add: () -> Void
  let remove: (DiaryEntry) throws -> Void
  @Binding var report: Bool
  @State private var pending: DiaryEntry?
  @State private var failed = false

  var body: some View {
    let summary = DiaryReport(items: items.filter { $0.moments == nil })
    List {
      Picker("View", selection: $report) {
        Text("Timeline").tag(false)
        Text("7-day report").tag(true)
      }.pickerStyle(.segmented).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
      if report {
        Section("For your optometrist") {
          Text("Self-reported difficulties").font(.headline)
          Text("Today and the previous six days · \(summary.entries.count) entries")
            .foregroundStyle(.secondary)
          ForEach(summary.counts, id: \.0) { activity, count in
            LabeledContent(activity.rawValue, value: String(count))
          }
        }
      }
      Section(report ? "Reports from the wearer" : "On this phone") {
        if (report ? summary.entries : items).isEmpty {
          ContentUnavailableView(
            "No entries yet", systemImage: "eye",
            description: Text("Use the camera to record a moment and describe what was difficult."))
        }
        ForEach(report ? summary.entries : items) { item in
          NavigationLink {
            DiaryDetail(item: item, store: store)
          } label: {
            HStack(spacing: 14) {
              if !report, let image = UIImage(contentsOfFile: store.photo(item).path) {
                Image(uiImage: image).resizable().scaledToFill().frame(width: 64, height: 72)
                  .clipped().clipShape(RoundedRectangle(cornerRadius: 10))
              }
              VStack(alignment: .leading, spacing: 5) {
                Label(
                  item.moments == nil ? item.activity.rawValue : "Consultation",
                  systemImage: item.moments != nil
                    ? "doc.text" : (item.hasVideo ? "video" : "photo")
                ).font(
                  .headline)
                Text(item.note).lineLimit(report ? nil : 2)
                if item.comparison == nil, let cm = item.cameraCM { Text("≈\(cm) cm from camera").font(.subheadline) }
                if let comparison = item.comparison { Text(comparison.summary).font(.subheadline) }
                if report, let transcript = item.transcript { Text(transcript).font(.subheadline) }
                Text(item.date.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                  .foregroundStyle(.secondary)
              }
            }
          }.swipeActions { Button("Delete", role: .destructive) { pending = item } }
        }
      }
    }.navigationTitle("Vision diary")
      .toolbar { Button("New entry", systemImage: "plus") { add() } }
      .confirmationDialog(
        "Delete this note and its media from your phone?",
        isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
        titleVisibility: .visible, presenting: pending
      ) { item in
        Button("Delete permanently", role: .destructive) {
          do { try remove(item) } catch { failed = true }
        }
      }
      .alert("Deletion failed", isPresented: $failed) { Button("OK") {} }
  }
}

struct DiaryDetail: View {
  let item: DiaryEntry
  let store: DiaryStore
  @State private var player: AVPlayer?
  @State private var pdf: ReportPDF?
  @State private var exporting = false
  @State private var prescription: Prescription?
  @State private var includePrescription = false
  @State private var scenes: [UUID: SceneEvidence] = [:]
  @State private var analyzing = true
  @State private var exportFailed = false
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        if let moments = item.moments {
          Text(item.note).font(.headline)
          PrescriptionPanel(item: item, store: store, rx: $prescription, include: $includePrescription)
          let review = OpticalReview(moments, prescription: prescription, scenes: scenes)
          if analyzing { ProgressView("Reviewing photos on this device…") }
          else if scenes.count < moments.filter(\.isPhoto).count {
            Text("Some photos could not be analyzed.").font(.caption)
          }
          Text("Optometrist review").font(.title2.bold())
          if let note = review.taskNote {
            Text("Opening note").font(.caption.bold()).foregroundStyle(.secondary)
            Text(note)
          }
          ForEach(review.observations, id: \.number) { row in
            Text(row.line).font(.subheadline.monospacedDigit())
          }
          ForEach(review.comparisons, id: \.self) { Text($0).font(.callout) }
          Text("What this means").font(.headline)
          ForEach(review.explanation, id: \.self) { Text($0).font(.callout) }
          Text("Suggested checks").font(.headline)
          ForEach(review.recommendations, id: \.self) { Text("• " + $0).font(.callout) }
          Text(OpticalReview.limitation).font(.caption).foregroundStyle(.secondary)
          Button("Export PDF", systemImage: "square.and.arrow.up") {
            do {
              pdf = try ReportPDF(entry: item, store: store, prescription: includePrescription ? prescription : nil, scenes: scenes)
              exporting = true
            } catch { exportFailed = true }
          }.buttonStyle(.borderedProminent).disabled(analyzing)
          Text("Photos and notes").font(.headline)
          ForEach(moments) { moment in
            Divider()
            Text(moment.date.formatted(date: .abbreviated, time: .standard)).font(.caption)
              .foregroundStyle(.secondary)
            if moment.isPhoto {
              if let image = UIImage(contentsOfFile: store.reportPhoto(item, moment).path) {
                Image(uiImage: image).resizable().scaledToFit()
              } else {
                Text("Image unavailable")
              }
            }
            Text(moment.caption)
          }
        } else {
          if let player {
            VideoPlayer(player: player).frame(height: 300)
          } else if let image = UIImage(contentsOfFile: store.photo(item).path) {
            Image(uiImage: image).resizable().scaledToFit()
          } else {
            Text("Image unavailable")
          }
          if item.comparison == nil, let cm = item.cameraCM { Text("≈\(cm) cm from camera").font(.subheadline) }
          if let comparison = item.comparison {
            Text("Photo 1 · " + comparison.first.label)
            if let second = UIImage(contentsOfFile: store.secondPhoto(item).path) {
              Image(uiImage: second).resizable().scaledToFit()
            }
            Text("Photo 2 · " + comparison.second.label)
            Text(
              comparison.first.source == "cameraMotion"
                ? "Clarity reported by wearer. Distances are approximate camera-to-scene estimates."
                : "Clarity reported by wearer. Earlier paper-reference estimate."
            ).font(.caption)
          }
          if let transcript = item.transcript {
            Text("Spoken account").font(.headline)
            Text(transcript)
          }
          Text(item.date.formatted()).foregroundStyle(.secondary)
          Text(item.note).font(.title3)
        }
      }.padding()
    }.navigationTitle(item.moments == nil ? item.activity.rawValue : "Report")
      .fileExporter(
        isPresented: $exporting, document: pdf, contentType: .pdf,
        defaultFilename: "Buddy Vision Report"
      ) { result in
        includePrescription = false
        pdf = nil
        if case .failure = result { exportFailed = true }
        pdf = nil
      }
      .alert("Could not export the complete report", isPresented: $exportFailed) { Button("OK") {} }
      .task(id: item.id) {
        analyzing = true
        scenes = [:]
        for photo in (item.moments ?? []).filter(\.isPhoto) {
          let result = await OpticalVision.scene(store.reportPhoto(item, photo))
          guard !Task.isCancelled else { return }
          scenes[photo.id] = result
        }
        analyzing = false
      }
      .onAppear { if item.hasVideo { player = AVPlayer(url: store.video(item)) } }
      .onDisappear { player?.pause() }
  }
}

private struct PrescriptionPanel: View {
  let item: DiaryEntry
  let store: DiaryStore
  @Binding var rx: Prescription?
  @Binding var include: Bool
  @State private var selection: PhotosPickerItem?
  @State private var importing = false
  @State private var busy = false
  @State private var error = ""
  @State private var confirmRemoval = false
  @State private var editingLens = false

  var body: some View {
    GroupBox("Spectacle prescription") {
      VStack(alignment: .leading, spacing: 10) {
        if let rx {
          DisclosureGroup("Review document (\(rx.pages.count) pages)") {
            ForEach(rx.pages.indices, id: \.self) { i in
              if let image = UIImage(data: rx.pages[i]) {
                Image(uiImage: image).resizable().scaledToFit()
              }
            }
          }
          Button(rx.checked == nil ? "Scan prescription values" : "Review checked values") {
            editingLens = true
          }.buttonStyle(.bordered)
          .sheet(isPresented: $editingLens) {
            LensEditor(prescription: rx) { value in
              var updated = rx
              updated.checked = value
              save(updated)
            }
          }
          Text("Did you wear glasses made to this prescription throughout?")
          Picker("Glasses worn", selection: Binding(get: { rx.wear }, set: { choice in
            var updated = rx
            updated.wear = choice
            save(updated)
          })) {
            ForEach(Prescription.Wear.allCases, id: \.self) { Text($0.rawValue).tag($0) }
          }.labelsHidden()
          Toggle("Include prescription in PDF", isOn: $include)
          if include { Text("All pages and personal details will be visible. Review before sharing.").font(.caption) }
          Button("Remove prescription", role: .destructive) { confirmRemoval = true }
        } else {
          Text("Attach a photo or PDF for the optometrist to read. Buddy keeps a local copy with this report.").font(.subheadline)
          HStack {
            PhotosPicker(selection: $selection, matching: .images) { Label("Photos", systemImage: "photo") }
            Button("Files", systemImage: "folder") { importing = true }
          }.buttonStyle(.bordered)
          if busy { ProgressView() }
        }
        if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red) }
      }.frame(maxWidth: .infinity, alignment: .leading).disabled(busy)
    }
    .onAppear {
      do { rx = try store.prescription(item) }
      catch { self.error = "Could not open the prescription. Check device storage and unlock the phone." }
    }
    .confirmationDialog("Remove the saved copy?", isPresented: $confirmRemoval) {
      Button("Remove", role: .destructive) { save(nil) }
    }
    .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf, .image]) { result in
      guard case .success(let url) = result else { return }
      load { try await Task.detached {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        return try file.read(upToCount: 20_000_001)
      }.value }
    }
    .onChange(of: selection) { _, photo in
      guard let photo else { return }
      load { try await photo.loadTransferable(type: Data.self) }
    }
  }

  private func save(_ value: Prescription?) {
    do {
      try store.savePrescription(value, for: item)
      rx = value
      include = false
      error = ""
    } catch { self.error = "Could not update the local copy." }
  }

  private func load(_ source: @escaping () async throws -> Data?) {
    busy = true
    Task {
      defer { busy = false; selection = nil }
      do {
        guard let bytes = try await source(), bytes.count <= 20_000_000 else { throw DiaryError.invalidMedia }
        let pages = try await Task.detached(priority: .userInitiated) { try Self.render(bytes) }.value
        save(Prescription(pages: pages))
      } catch { self.error = "Choose a readable image or unlocked PDF of 1–4 pages, up to 20 MB." }
    }
  }

  nonisolated private static func render(_ bytes: Data) throws -> [Data] {
    if let pdf = PDFDocument(data: bytes) {
      guard !pdf.isLocked, (1...4).contains(pdf.pageCount) else { throw DiaryError.invalidMedia }
      return try (0..<pdf.pageCount).map { i in
        guard let page = pdf.page(at: i),
          let data = page.thumbnail(of: CGSize(width: 1800, height: 1800), for: .cropBox)
            .jpegData(compressionQuality: 0.93) else { throw DiaryError.invalidMedia }
        return data
      }
    }
    let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 2000]
    guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
      let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: 0.93)
    else { throw DiaryError.invalidMedia }
    return [jpeg]
  }
}

private struct LensEditor: View {
  let prescription: Prescription
  let save: (LensDraft?) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var draft = LensDraft()
  @State private var scanning = true
  @State private var empty = false
  @State private var confirmed = false
  var body: some View {
    NavigationStack {
      Form {
        Section("Original · scroll sideways for details") {
          ForEach(prescription.pages.indices, id: \.self) { i in
            if let image = UIImage(data: prescription.pages[i]) {
              ScrollView(.horizontal) {
                Image(uiImage: image).resizable().scaledToFit().frame(height: 400)
              }
            }
          }
        }
        if scanning {
          ProgressView("Reading locally…")
        } else {
          Section {
            if empty { Text("No complete table recognized. Enter only values you can verify.") }
            Text("Check each eye, decimal and sign. Use + or − for powers, e.g. -1.25. Axis is 0–180°. Leave missing or uncertain values blank.")
          }
          ForEach(0..<2, id: \.self) { eye in
            Section(eye == 0 ? "Right eye · OD" : "Left eye · OS") {
              ForEach(0..<4, id: \.self) { j in
                let index = 4 * eye + j
                LabeledContent(LensDraft.names[j]) {
                  TextField(j == 2 ? "degrees" : "dioptres", text: Binding(
                    get: { draft.fields[index] },
                    set: {
                      draft.fields[index] = $0.replacingOccurrences(of: "−", with: "-")
                      confirmed = false
                    })).keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing)
                }
              }
            }
          }
          Section {
            if !draft.valid { Text("Enter signed powers or a valid axis to save.").font(.caption) }
            Toggle("I compared every entered value with the original", isOn: $confirmed)
            Button("Save checked values") { save(draft); dismiss() }.disabled(!draft.valid || !confirmed)
            if prescription.checked != nil {
              Button("Clear saved values", role: .destructive) { save(nil); dismiss() }
            }
          }
        }
      }.navigationTitle("Verify prescription").navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        .task {
          if let checked = prescription.checked, checked.valid { draft = checked }
          else { draft = await OpticalVision.transcription(prescription.pages) }
          empty = !draft.valid
          scanning = false
        }
    }
  }
}
