import SwiftUI
import AVFoundation
import SwiftData
import Network
import Vision
import PhotosUI
import UIKit

@Model final class Archive {
    var data: Data
    init(data: Data) { self.data = data }
}
@main struct BuddyApp: App {
    private let storage = Result { () throws -> ModelContainer in
        var directory = URL.applicationSupportDirectory.appending(path:"BuddyPrivate",directoryHint:.isDirectory)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,
                                               attributes:[.protectionKey:FileProtectionType.complete])
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try directory.setResourceValues(attributes)
        let configuration = ModelConfiguration(url:directory.appending(path:"memory.sqlite"),cloudKitDatabase:.none)
        return try ModelContainer(for:Archive.self,configurations:configuration)
    }
    var body: some Scene {
        WindowGroup {
            switch storage {
            case .success(let container): Home().modelContainer(container)
            case .failure: ContentUnavailableView("Private memory unavailable",systemImage:"lock.fill",description:Text("Unlock the device and reopen Buddy."))
            }
        }
    }
}
@MainActor final class LinkState: ObservableObject {
    @Published var status = "Checking network"
    @Published var changes = 0
    let monitor = NWPathMonitor()
    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self else { return }
                let next = path.status == .satisfied ? "Connected" : "Offline"
                if self.status != "Checking network", next != self.status { self.changes += 1 }
                self.status = next
            }
        }
        monitor.start(queue:DispatchQueue(label:"buddy.network"))
    }
    deinit { monitor.cancel() }
}
struct Home: View {
    @Environment(\.modelContext) var db
    @StateObject var voice = Voice()
    @StateObject var link = LinkState()
    @State var brain = Brain()
    @State var archive: Archive?
    @State var ready = false
    @State var draft = ""
    @State var answer = ""
    @State private var preview = ""
    @State var route = "On device"
    @State var locale = "en-IN"
    @State var turn = UUID()
    @State var count = 0
    @State var blocks = 0
    @State var trace: [CallMetric] = []
    @State var task: Task<Void,Never>?
    @State var cloudCalls = 0
    @State var confirmedCost = 0.0
    @State var unresolved = 0
    @State var showCamera = false
    @State private var frames: [FrameTry] = []
    @State private var selectedFrame: FrameTry?
    @State private var pendingPhoto: UIImage?
    @State private var labelFrame = false
    @State private var capturingFrame = true
    @State private var frameError = ""
    private let frameStore = FrameStore(root: URL.applicationSupportDirectory.appending(path:"BuddyPrivate/Frames",directoryHint:.isDirectory))
    private var hasCamera: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }
    private let diary = DiaryStore(root: URL.applicationSupportDirectory.appending(path:"BuddyPrivate/Diary",directoryHint:.isDirectory))
    @State private var entries: [DiaryEntry] = []
    @Environment(\.scenePhase) private var scenePhase
    @State private var handsFree = false
    @State private var voicePicker = false
    @State private var consultationOpen = false
    @State private var wakeTask: Task<Void,Never>?
    @State private var tab = 0
    @State private var captureNote: String?
    @State private var dialogue = false
    @State private var confirmDiarySave = false
    @State private var spokenCapture: SpokenCapture.Kind?
    @State private var report = false
    @State private var diaryError = false
    @State private var latest: DiaryEntry?
    private var canWake: Bool {
        handsFree && ready && !consultationOpen && tab == 0 && scenePhase == .active && !voicePicker &&
        captureNote == nil && latest == nil && !showCamera && !labelFrame && pendingPhoto == nil
    }
    private func updateWake() {
        wakeTask?.cancel()
        guard canWake else {
            if voice.wakeSession { voice.cancel() }
            return
        }
        guard voice.status == "Ready" else { return }
        wakeTask = Task {
            try? await Task.sleep(for:.milliseconds(250))
            guard !Task.isCancelled, canWake, voice.status == "Ready" else { return }
            await voice.listen(locale:locale,wake:true) { command in
                guard canWake else { return }
                submit(command,spoken:true)
            }
        }
    }
    var body: some View {
        TabView(selection:$tab) {
            NavigationStack {
                VStack(alignment:.leading,spacing:18) {
                    CallHeader(network:link.status, latest:trace.first, total:confirmedCost, pending:unresolved)
                    Picker("Language",selection:$locale) {
                        Text("English").tag("en-IN")
                        Text("हिन्दी / Hinglish").tag("hi-IN")
                        Text("தமிழ்").tag("ta-IN")
                    }.pickerStyle(.segmented)
                    HStack(spacing:24) {
                        Toggle("Hey Buddy", isOn:$handsFree)
                        Button("Voice",systemImage:"speaker.wave.2") {
                            interrupt()
                            voicePicker = true
                        }.buttonStyle(.bordered)
                    }
                    Text(voice.status).font(.caption.bold()).foregroundStyle(.secondary)
                    ScrollView {
                        if let selectedFrame, let photo = UIImage(contentsOfFile:frameStore.image(selectedFrame).path) {
                            Image(uiImage:photo).resizable().scaledToFit().frame(maxHeight:230).accessibilityLabel(selectedFrame.name)
                        }
                        Text(preview.isEmpty ? (answer.isEmpty ? "Talk to Buddy" : answer) : preview).font(.title2).frame(maxWidth:.infinity,alignment:.leading) }
                    HStack {
                        Button("Log difficulty",systemImage:"eye") { interrupt(); captureNote = "" }
                        Button("Start report",systemImage:"doc.badge.plus") { interrupt(); consultationOpen = true }
                    }.buttonStyle(.bordered).disabled(diaryError)
                    Text(route).font(.caption.monospaced())
                    HStack {
                        Button {
                            if voice.listening && !voice.waitingForWake { voice.commit() }
                            else { interrupt(); Task { await voice.listen(locale:locale) { submit($0,spoken:true) } } }
                        } label: {
                            Label(voice.listening && !voice.waitingForWake ? "Finish" : "Speak",systemImage:voice.listening ? "waveform":"mic.fill")
                                .symbolEffect(.pulse,isActive:voice.listening).frame(maxWidth:.infinity)
                        }.buttonStyle(.borderedProminent)
                        Menu {
                            Button(hasCamera ? "Remember a frame" : "Remember frame from photo") {
                                interrupt(); capturingFrame = true; showCamera = true
                            }.disabled(!frameError.isEmpty)
                            Button("Read camera text") { interrupt(); capturingFrame = false; showCamera = true }.disabled(!hasCamera)
                        } label: { Label("Camera",systemImage:"camera").labelStyle(.iconOnly) }
                    }.controlSize(.large)
                    HStack {
                        SecureField("Type a question",text:$draft).onSubmit { sendDraft() }
                        Button("Send") { sendDraft() }.disabled(draft.isEmpty)
                    }.padding().background(.thinMaterial,in:RoundedRectangle(cornerRadius:14))
                }.padding(22).navigationTitle("Buddy").disabled(!ready)
            }.tabItem { Label("Talk",systemImage:"waveform") }.tag(0)
            NavigationStack {
                if diaryError {
                    ContentUnavailableView("Diary unavailable",systemImage:"lock",description:Text("Unlock the device and reopen Buddy."))
                } else {
                    DiaryView(items:entries,store:diary,add:{ interrupt(); captureNote = "" },remove:{ item in
                        try diary.delete(item)
                        entries.removeAll { $0.id == item.id }
                        interrupt()
                        answer = ""
                    },report:$report)
                }
            }.tabItem { Label("Diary",systemImage:"eye") }.tag(1)
            NavigationStack {
                List {
                    Section("Tried frames") {
                        if !frameError.isEmpty { Text(frameError) }
                        ForEach(frames.reversed()) { item in
                            NavigationLink {
                                ScrollView {
                                    if let photo = UIImage(contentsOfFile:frameStore.image(item).path) {
                                        Image(uiImage:photo).resizable().scaledToFit()
                                    }
                                    Text(FrameRecall.description(item,history:frames))
                                    Text(item.observed.formatted()).foregroundStyle(.secondary)
                                }.padding().navigationTitle(item.name)
                            } label: { Text("#" + String(item.sequence) + "  " + item.name) }
                        }
                    }
                    Section("Personal facts") { ForEach(Array(brain.facts.reversed())) { fact in
                    VStack(alignment:.leading) {
                        Text(fact.value).font(.headline)
                        let current = brain.facts.last(where:{$0.attribute == fact.attribute})?.id == fact.id
                        Text("\(fact.attribute) · \(current ? "Current" : "Previous")")
                        Text("Private · " + fact.id.uuidString.prefix(8)).font(.caption)
                    }
                } } }.navigationTitle("Memory")
            }.tabItem { Label("Memory",systemImage:"book") }.tag(2)
            NavigationStack {
                List {
                    NavigationLink("Diagnostics") { HealthView() }
                    LabeledContent("Saved diary entries",value:String(entries.count))
                    LabeledContent("Completed turns",value:String(count))
                    LabeledContent("Privacy blocks",value:String(blocks))
                    LabeledContent("Network transitions",value:String(link.changes))
                    LabeledContent("Cloud calls",value:String(cloudCalls))
                    LabeledContent("Confirmed API charges",value:CallMetric.amount(confirmedCost))
                    if let latest = trace.first {
                        LabeledContent("Latest call", value:latest.summary)
                    }
                    LabeledContent("Pending confirmations",value:String(unresolved))
                }.navigationTitle("Dashboard")
            }.tabItem { Label("Dashboard",systemImage:"chart.bar") }.tag(3)
            NavigationStack {
                List {
                    Section {
                        ForEach(trace) { row in CallRow(row:row) }
                    } header: { Text("This session · latest first") }
                    footer: { Text("Latency runs from submitted text or captured image to response readiness. It excludes dictation and speech playback. API time is included in latency. Pending charges are excluded from the confirmed total.") }
                }.navigationTitle("Execution trace")
            }.tabItem { Label("Trace",systemImage:"list.bullet") }.tag(4)
        }.tint(.teal)
        .onChange(of:canWake) { _,_ in updateWake() }
        .onChange(of:voice.status) { _,status in
            if status == "Ready" { updateWake() }
        }
        .onChange(of:handsFree) { _,enabled in
            if enabled && !voice.listening && voice.status != "Speaking" && voice.status != "Thinking" {
                voice.cancel()
                updateWake()
            }
        }
        .onChange(of:locale) { _,_ in interrupt(); updateWake() }
        .onChange(of:scenePhase) { _,phase in
            if phase == .background { interrupt() }
        }
        .sheet(isPresented:$consultationOpen) {
            ConsultationView(voice:voice,locale:locale,store:diary) { entry in
                entries.insert(entry,at:0)
                answer = "Your report is in Diary."
                report = false
                route = "LOCAL_MEMORY"
            }
        }
        .sheet(isPresented:$voicePicker, onDismiss:{ voice.cancel(); updateWake() }) {
            BuddyVoicePicker(voice:voice,locale:locale)
        }
        .task {
            do {
                Diagnostics.shared.add(.launched)
                Task { await Diagnostics.tamilCheck() }
                archive = try db.fetch(FetchDescriptor<Archive>()).first
                if let archive { brain = try JSONDecoder().decode(Brain.self,from:archive.data) }
                do { try frameStore.prepare(); frames = try frameStore.history() }
                catch { frameError = "Frame memory unavailable. Reopen Buddy." }
                do { entries = try diary.load(); Diagnostics.shared.add(.diaryLoaded) }
                catch { Diagnostics.shared.add(.diaryUnavailable); diaryError = true }
                ready = true
                Local.prime()
            } catch { Diagnostics.shared.add(.memoryUnavailable); answer = "Memory unavailable. Reopen Buddy." }
        }.sheet(isPresented:Binding(get:{ captureNote != nil },set:{ if !$0 { captureNote = nil; spokenCapture = nil; dialogue = false } }),onDismiss:{
            if confirmDiarySave {
                confirmDiarySave = false
                voice.speak(locale.hasPrefix("hi") ? "आपकी डायरी में सेव हो गया।" : "Saved to your vision diary.",locale:locale)
            }
        }) {
            DiaryCapture(voice:voice,locale:locale,automatic:spokenCapture,conversational:dialogue,save:{ note,activity,media in
                let entry = try diary.save(note:note,activity:activity,photo:media.photo,clip:media.clip,date:media.captured,comparison:media.comparison,second:media.second,transcript:media.transcript, cameraCM:media.cameraCM)
                confirmDiarySave = dialogue
                entries.insert(entry,at:0)
                selectedFrame = nil
                route = "LOCAL_MEMORY"
                answer = "Saved to your vision diary."
                report = media.comparison != nil || media.clip != nil
                tab = 1
            },note:captureNote ?? "")
        }.sheet(item:$latest) { item in
            NavigationStack { DiaryDetail(item:item,store:diary).toolbar { Button("Done") { latest = nil } } }
        }.sheet(isPresented:$labelFrame,onDismiss:{ pendingPhoto = nil }) {
            if let pendingPhoto {
                FrameCapture(image:pendingPhoto,history:frames) { data,name,place,existing in
                    let item = try frameStore.save(image:data,name:name,location:place,existing:existing)
                    frames.append(item)
                    selectedFrame = item
                    answer = "Saved " + FrameRecall.description(item,history:frames)
                    route = "LOCAL_MEMORY"
                }
            }
        }.sheet(isPresented:$showCamera,onDismiss:{ if pendingPhoto != nil { labelFrame = true } }) {
            Camera(source:hasCamera ? .camera : .photoLibrary) { photo in
                showCamera = false
                if capturingFrame { pendingPhoto = photo; return }
                guard let photo, let media = try? DiaryMedia.image(photo) else { return }
                let id = turn, start = CallMetric.clock
                task = Task {
                    voice.status = "Reading"
                    let reading = await TextReader.read(media.photo)
                    let cancelled = turn != id || Task.isCancelled
                    record(id,start,"PRIVATE_LOCAL",provider:"Vision OCR",status:cancelled ? "Cancelled" : "Complete")
                    guard !cancelled else { return }
                    selectedFrame = nil
                    route = "PRIVATE_LOCAL"
                    answer = reading
                    count += 1
                    voice.speak(reading,locale:locale)
                }
            }
        }
    }
    func record(_ id: UUID, _ start: Double, _ route: String, provider: String = "On device",
                status: String = "Complete", apiMS: Double? = nil, cost: Double? = 0, usage: PublicSkill.Usage? = nil) {
        let metric = CallMetric(id:id,route:route,provider:provider,status:status,
            elapsedMS:(CallMetric.clock-start)*1000,apiMS:apiMS,cost:cost,usage:usage,started:start)
        let position = trace.firstIndex { $0.started < start } ?? trace.endIndex
        trace.insert(metric,at:position)
    }
    func interrupt() { preview = ""; turn = UUID(); task?.cancel(); voice.cancel() }
    func sendDraft() {
        let text = draft
        draft = ""
        if !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { submit(text) }
    }
    func handleDiary(_ query:DiaryQuery, text:String, spoken:Bool) {
        Diagnostics.shared.add(.diaryCommand)
        route = "LOCAL_MEMORY"
        count += 1
        let hindi = locale.hasPrefix("hi")
        if diaryError { answer = "Diary unavailable. Please reopen Buddy." }
        else {
            switch query {
            case .capture:
                dialogue = spoken
                captureNote = text
                answer = hindi ? "फ़ोटो या वीडियो लें और अपनी दिक्कत बताएं।" : "Choose a photo or clip, then confirm your description."
            case .report:
                report = true
                tab = 1
                let summary = DiaryReport(items:entries)
                answer = hindi ? summary.hindiSummary : summary.summary
            case .history:
                report = false
                tab = 1
                answer = hindi ? "आपकी डायरी में \(entries.count) एंट्री हैं।" : "Your vision diary has \(entries.count) entries."
            case .byActivity(let activity):
                latest = entries.first { $0.activity == activity }
                let prefix = hindi ? activity.hindiName + " की पिछली एंट्री। " : "Your last " + activity.rawValue + " entry. "
                answer = latest.map { prefix + $0.note } ?? (hindi ? "इसकी कोई एंट्री नहीं है।" : "I have no saved entries for that activity.")
            case .latest:
                latest = entries.first
                answer = latest.map { (hindi ? "आपकी पिछली एंट्री। " : "Your last entry. ") + $0.note } ?? (hindi ? "आपकी डायरी खाली है।" : "You have no saved vision entries.")
            }
        }
        if !dialogue { voice.speak(answer,locale:locale) }
    }
    func submit(_ text:String,camera:Bool = false,spoken:Bool = false) {
        let lastSound = spoken ? voice.lastSpeechEnd : nil
        interrupt()
        let id = turn, start = CallMetric.clock
        selectedFrame = nil
        if !camera, ReportIntent.parse(text) == .start {
            count += 1
            route = "LOCAL_MEMORY"
            if diaryError { answer = "Diary unavailable. Please reopen Buddy." }
            else { consultationOpen = true }
            record(id,start,route,provider:"Report",status:diaryError ? "Failed" : "Complete")
            return
        }
        if !camera, ["என் அறிக்கையை காட்டு","என் ரிப்போர்ட் காட்டு","என் ரிப்போர்ட்டை காட்டு","கடைசி ரிப்போர்ட் காட்டு","show my report","show my last report","open my last report","show my consultation report"].contains(text.lowercased().trimmingCharacters(in:.punctuationCharacters.union(.whitespacesAndNewlines))) {
            latest = entries.first { $0.moments != nil }
            answer = locale.hasPrefix("ta") ? (latest == nil ? "இதுவரை அறிக்கை இல்லை." : "இதோ உங்கள் கடைசி அறிக்கை.") : latest == nil ? "No saved reports yet. Say start a report." : "Here’s your latest report."
            count += 1
            route = "LOCAL_MEMORY"
            record(id,start,route,provider:"Report recall")
            voice.speak(answer,locale:locale)
            return
        }
        if spoken, !camera, tab == 0, captureNote == nil, !diaryError,
           let request = SpokenCapture.parse(text) {
            dialogue = true
            Diagnostics.shared.add(.captureCommand)
            spokenCapture = request.kind
            captureNote = request.note
            answer = "Review the capture and your note before saving."
            route = "PRIVATE_LOCAL"
            count += 1
            record(id,start,route,provider:"Capture command")
            return
        }
        var next = brain
        let result = next.reply(text,camera:camera,turn:id)
        if !camera, let query = DiaryQuery.resolve(text), !DiaryStore.sensitive(text) {
            handleDiary(query,text:text,spoken:spoken)
            record(id,start,route,provider:"Diary")
            return
        }
        if !camera, result.route != "PRIVATE_LOCAL", let recall = FrameRecall.resolve(text,history:frames) {
            switch recall {
            case .show(let item):
                selectedFrame = item
                answer = FrameRecall.description(item,history:frames)
            case .message(let message): answer = frameError.isEmpty ? message : frameError
            }
            route = "LOCAL_MEMORY"
            count += 1
            record(id,start,route,provider:"Frame recall")
            voice.speak(answer,locale:locale)
            return
        }
        if next.facts.count != brain.facts.count {
            do {
                let data = try JSONEncoder().encode(next)
                let row = archive ?? Archive(data:data)
                if archive == nil { db.insert(row) }
                row.data = data
                try db.save()
                archive = row
                brain = next
            } catch { db.rollback(); record(id,start,"LOCAL_MEMORY",status:"Failed"); answer = "Could not save memory."; return }
        }
        voice.status = "Thinking"
        task = Task {
            var reply = result.text, selected = result.route
            var firstText: Double?
            var spokenAnswer: String?
            var cost: Double? = 0
            var apiMS: Double?
            var usage: PublicSkill.Usage?
            var provider = "On device"
            var outcome = "Complete"
            var attemptedRoute: String?
            let backend = ProcessInfo.processInfo.environment["BUDDY_BACKEND_URL"].flatMap(URL.init(string:))
            guard turn == id, !Task.isCancelled else {
                record(id,start,selected,status:"Cancelled")
                return
            }
            if let op = PublicOperation.route(text,facts:brain.facts,camera:camera,connected:link.status == "Connected",
                                              privateTurn:selected == "PRIVATE_LOCAL",backend:backend) {
                provider = op.isWeather ? "Open-Meteo" : "Sarvam 105B"
                attemptedRoute = op.isWeather ? "LIVE_SEARCH" : "CLOUD_REASONING"
                cloudCalls += 1
                if !op.isWeather { unresolved += 1; cost = nil }
                let apiStart = CallMetric.clock
                do {
                    let value: PublicSkill.Result
                    if op.isWeather { value = try await PublicSkill.weather(op,id:id) }
                    else if let backend { value = try await PublicSkill.call(op,id:id,base:backend) }
                    else { throw URLError(.badURL) }
                    cost = value.costINR
                    usage = value.usage
                    confirmedCost += value.costINR
                    if !op.isWeather { unresolved -= 1 }
                    spokenAnswer = value.text
                    reply = value.text + " (" + value.source + ")"
                    selected = op.isWeather ? "LIVE_SEARCH" : "CLOUD_REASONING"
                } catch {
                    if let billed = error as? PublicSkill.Failure, let amount = billed.costINR {
                        cost = amount
                        usage = billed.usage
                        confirmedCost += amount
                        unresolved -= 1
                    }
                    reply = "The public service is unavailable."
                    selected = "SAFE_FALLBACK"
                    outcome = "Failed"
                }
                apiMS = (CallMetric.clock-apiStart)*1000
            } else if selected == "LOCAL_LLM" && locale.hasPrefix("ta") {
                reply = "பெயர், ஊர், பார்வை அறிக்கை பற்றி கேளுங்கள். மற்ற கேள்விகளுக்கு ஆங்கிலத்தில் முயற்சி செய்யுங்கள்."
                selected = "SAFE_FALLBACK"
            } else if selected == "LOCAL_LLM" {
                provider = "Apple Foundation Models"
                attemptedRoute = "LOCAL_LLM"
                do {
                    if let generated = try await Local.generate(text,locale:locale,preview: { partial in
                        guard turn == id, !Task.isCancelled else { return }
                        if firstText == nil { firstText = (CallMetric.clock-start)*1000 }
                        preview = partial
                    }) {
                        Diagnostics.shared.add(.localModel)
                        reply = generated
                    } else {
                        Diagnostics.shared.add(.localUnavailable)
                        selected = "SAFE_FALLBACK"
                    }
                } catch {
                    Diagnostics.shared.add(.localFailed)
                    selected = "SAFE_FALLBACK"
                }
            }
            let cancelled = turn != id || Task.isCancelled
            if selected == "SAFE_FALLBACK" && outcome == "Complete" { outcome = "Fallback" }
            record(id,start,attemptedRoute ?? selected,provider:provider,status:cancelled ? "Cancelled" : outcome,
                   apiMS:apiMS,cost:cost,usage:usage)
            guard !cancelled else { return }
            preview = ""
            if let firstText, let index = trace.firstIndex(where: { $0.id == id }) { trace[index].firstTextMS = firstText }
            answer = reply
            route = selected
            count += 1
            if selected == "PRIVATE_LOCAL" { blocks += 1 }
            voice.speakMeasured(spokenAnswer ?? reply,locale:locale,onStart: { time in
                guard let index = trace.firstIndex(where: { $0.id == id }) else { return }
                trace[index].speechMS = (time-start)*1000
                // Start the next empty session only once playback has started.
                if trace[index].route == "LOCAL_LLM" { Local.prime() }
                if let lastSound, lastSound <= start, start - lastSound < 5 {
                    trace[index].voiceWaitMS = (time-lastSound)*1000
                }
            })
        }
    }
}
struct Camera: UIViewControllerRepresentable {
    var source: UIImagePickerController.SourceType = .camera
    let received: (UIImage?)->Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = source
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller:UIImagePickerController,context:Context) {}
    final class Coordinator: NSObject, UIImagePickerControllerDelegate,UINavigationControllerDelegate {
        let parent: Camera
        init(_ parent:Camera) { self.parent = parent }
        func imagePickerController(_ picker:UIImagePickerController,didFinishPickingMediaWithInfo info:[UIImagePickerController.InfoKey:Any]) {
            parent.received(info[.originalImage] as? UIImage)
        }
        func imagePickerControllerDidCancel(_ picker:UIImagePickerController) { parent.received(nil) }
    }
}

private struct BuddyVoicePicker: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var voice: Voice
    let locale: String
    @State private var selected = ""
    @State private var choices: [AVSpeechSynthesisVoice] = []

    var body: some View {
        NavigationStack {
            List {
                Section("Tap a voice to select and hear it") {
                    ForEach(choices,id: \.identifier) { option in
                        Button {
                            selected = option.identifier
                            UserDefaults.standard.set(selected,forKey:"buddy.voice." + locale)
                            let sample = locale.hasPrefix("ta") ? "வணக்கம். நான் பட்டி. எப்படி உதவலாம்?" : locale.hasPrefix("hi") ? "मैं बडी हूँ। आज मैं आपकी क्या मदद करूँ?" : "Hi, I’m Buddy. What can I help you with today?"
                            voice.speak(sample,locale:locale)
                        } label: {
                            HStack {
                                Text(option.name).foregroundStyle(.primary)
                                Text(option.language).font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                if option.identifier == selected { Image(systemName:"checkmark") }
                            }
                        }
                    }
                }
            }.navigationTitle("Buddy’s voice")
                .toolbar { Button("Done") { dismiss() } }
                .onAppear {
                    choices = Voice.choices(locale)
                    selected = Voice.preferredVoice(locale)?.identifier ?? ""
                }
        }
    }
}

private struct CallHeader: View {
    let network: String
    let latest: CallMetric?
    let total: Double
    let pending: Int
    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Label(network,systemImage:"network")
                Spacer()
                if pending > 0 { Text("\(pending) pending").foregroundStyle(.orange) }
            }.font(.caption.weight(.medium))
            HStack(spacing: 8) {
                if let wait = latest?.voiceWaitMS {
                    metric("Voice wait ≈",CallMetric.latency(wait))
                } else {
                    metric("Latency",latest.map { CallMetric.latency($0.elapsedMS) } ?? "—")
                }
                Divider().frame(height:32)
                metric("Last cost",latest.map { CallMetric.amount($0.cost) } ?? "—")
                Divider().frame(height:32)
                metric("Total cost",CallMetric.amount(total))
            }.padding(.vertical,9).background(.teal.opacity(0.10),in:RoundedRectangle(cornerRadius:12))
        }
    }
    private func metric(_ label:String,_ value:String) -> some View {
        VStack(spacing:2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.63)
        }.frame(maxWidth:.infinity)
    }
}

private struct CallRow: View {
    let row: CallMetric
    var body: some View {
        VStack(alignment:.leading,spacing:5) {
            HStack { Text(row.provider).bold(); Spacer(); Text(row.status).font(.caption) }
            Text(row.summary).font(.headline.monospacedDigit()).foregroundStyle(.teal)
            if let ms = row.voiceWaitMS { Text("Last sound to speech start ≈ " + CallMetric.latency(ms)).font(.caption) }
            if let ms = row.firstTextMS { Text("First text · " + CallMetric.latency(ms)).font(.caption) }
            if let ms = row.speechMS { Text("Submit to speech start · " + CallMetric.latency(ms)).font(.caption) }
            if let ms = row.apiMS { Text("API round trip · " + CallMetric.latency(ms)).font(.caption) }
            if let u = row.usage { Text("Tokens · \(u.input) in (\(u.cached) cached) · \(u.output) out").font(.caption) }
            Text("\(row.route) · \(row.id.uuidString.prefix(8))").font(.caption.monospaced()).foregroundStyle(.secondary)
        }.padding(.vertical,3)
    }
}
