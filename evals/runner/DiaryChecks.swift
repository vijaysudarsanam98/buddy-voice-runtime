import Foundation

func testDiary() throws {
  precondition(
    SpokenCapture.parse("Hey Buddy, take a photo, I can’t read this label.")
      == SpokenCapture(kind: .photo, note: "I can’t read this label"))
  precondition(SpokenCapture.parse("Photo lo")?.kind == .photo)
  precondition(SpokenCapture.parse("फोटो लो")?.kind == .photo)
  precondition(SpokenCapture.parse("Record a short video, laptop text is blurry")?.kind == .video)
  for phrase in [
    "don't take a photo", "Take a photo cancel", "take a photo my PIN is 5238",
    "Read the words take a photo", "I cannot read this",
  ] {
    precondition(SpokenCapture.parse(phrase) == nil)
  }
  precondition(DiaryDialogue.interpret("Photo, please.", at: .choose) == .photo)
  precondition(DiaryDialogue.interpret("वीडियो", at: .choose) == .video)
  precondition(DiaryDialogue.interpret("Read it", at: .review) == .read)
  precondition(DiaryDialogue.interpret("Save it", at: .review) == .save)
  precondition(DiaryDialogue.interpret("Save it", at: .choose) == .retry)
  precondition(DiaryDialogue.interpret("Don't save it", at: .review) == .retry)
  precondition(DiaryDialogue.interpret("yes", at: .review) == .retry)
  precondition(DiaryDialogue.interpret("My OTP is 1234", at: .describe) == .retry)
  precondition(DiaryDialogue.interpret("Change the note", at: .review) == .describe)
  precondition(DiaryDialogue.interpret("Text is small", at: .describe) == .note("Text is small"))
  precondition(DiaryDialogue.interpret("Cancel", at: .describe) == .cancel)
  precondition(SpokenCapture.parse("capture what I'm looking at")?.kind == .photo)
  precondition(SpokenCapture.parse("capture the image")?.kind == .photo)
  precondition(SpokenCapture.parse("capture the video")?.kind == .video)
  precondition(DiaryDialogue.interpret("record video",at:.choose) == .video)
  precondition(RecordingWords.stop("The screen is blurry. Stop recording."))
  precondition(!RecordingWords.stop("I stopped reading"))
  precondition(Clarity.parse("not clear") == .blurry)
  precondition(Clarity.parse("second") == .clearer)
  var tracking = TargetDistance()
  let near = (0..<8).map { SIMD3<Float>(Float($0)*0.002,0,-0.4) }
  let far = near.map { SIMD3<Float>($0.x,0,-0.7) }
  for _ in 0..<4 { precondition(tracking.update(points:near) == nil) }
  precondition(tracking.update(points:near) == 40)
  precondition(tracking.update(points:far) == nil)
  precondition(tracking.update(points:near + far) == nil)
  for _ in 0..<4 { precondition(tracking.update(points:far) == nil) }
  precondition(tracking.update(points:far) == 70)
  precondition(tracking.update(points:[]) == nil)
  precondition(tracking.update(points:Array(repeating:SIMD3<Float>(1,0,-0.4), count:10)) == nil)
  for _ in 0..<4 { precondition(tracking.update(points:[],plane:0.52) == nil) }
  precondition(tracking.update(points:[],plane:0.52) == 52)
  let sparse = Array(near.prefix(2))
  precondition(tracking.update(points:sparse,plane:1.2) == nil)
  for _ in 0..<5 {
    precondition(tracking.update(points:[],estimatedPlane:0.4) == nil)
    precondition(tracking.update(points:[],plane:.nan) == nil)
  }
  for _ in 0..<4 { precondition(tracking.update(points:sparse,estimatedPlane:0.4) == nil) }
  precondition(tracking.update(points:sparse,estimatedPlane:0.4) == 40)
  precondition(tracking.update(points:near + far,plane:0.4) == nil)
  print("Distance checks passed · stable surfaces, sparse features, conflicting depth and tracking loss")
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let store = DiaryStore(root: directory)
  let now = Date()
  let photo = Data([1, 2, 3])
  let pair = Comparison(first:ViewingSample(cm:40,rating:.blurry),second:ViewingSample(cm:60,rating:.clearer))
  let comparison = try store.save(note:"Type",activity:.document,photo:photo,clip:nil,comparison:pair,second:Data([4]))
  let reloaded = try store.load()
  precondition(reloaded.first?.comparison?.second.rating == .clearer)
  let second = try Data(contentsOf:store.secondPhoto(comparison))
  precondition(second == Data([4]))
  try store.delete(comparison)
  for phrase in ["Start a report", "Can you start a new vision report?", "रिपोर्ट शुरू करो"] {
    precondition(ReportIntent.parse(phrase) == .start)
  }
  precondition(ReportIntent.parse("End the report") == .end)
  precondition(ReportIntent.parse("Take another photo") == .photo)
  precondition(ReportIntent.parse("Don't end the report") == .note("Don't end the report"))
  precondition(ReportIntent.parse("My OTP is 1234") == .blocked)
  let last = ReportIntent.splitTurn("The second photo is clearer, end the report.")
  precondition(last.note == "The second photo is clearer" && last.action == .end)
  precondition(ReportIntent.splitTurn("Please don't end the report").action != .end)
  precondition(ReportIntent.splitTurn("I can barely read the label and take a photo").action == .photo)
  var tamil = Brain()
  precondition(tamil.reply("என் பெயர் விஜய்").route == "LOCAL_MEMORY")
  precondition(tamil.reply("என் பெயர் என்ன?").text == "விஜய்")
  precondition(tamil.reply("என் அம்மாவின் பெயர் என்ன?").text.contains("தெரியவில்லை"))
  precondition(tamil.reply("என் ஊர் மதுரை").route == "LOCAL_MEMORY")
  precondition(tamil.reply("நான் சென்னையில் வசிக்கிறேன்").route == "LOCAL_MEMORY")
  precondition(tamil.reply("என் ஊர் என்ன").text == "சென்னை")
  precondition(tamil.reply("நான் முன்பு எங்கே வசித்தேன்").text == "மதுரை")
  precondition(tamil.reply("என் கடவுச்சொல் ரகசியம்").route == "PRIVATE_LOCAL")
  precondition(WakePhrase.command(in:"ஹே பட்டி படம் எடு") == "படம் எடு")
  precondition(ReportIntent.parse("ரிப்போர்ட் தொடங்கு") == .start)
  precondition(ReportIntent.parse("படம் எடு") == .photo)
  precondition(ReportIntent.parse("படம் எடுக்க வேண்டாம்") != .photo)
  precondition(ReportIntent.parse("ரிப்போர்ட் முடி") == .end)
  let a = ReportMoment(cm:32), b = ReportMoment(cm:51)
  precondition(OpticalReview([a, ReportMoment(words:"மங்கலா தெரியுது"), b, ReportMoment(words:"அதே பொருள், தெளிவா தெரியுது")]).comparisons.count == 1)
  print("Tamil memory, privacy, wake, commands and comparison checks passed")
  let moments = [ReportMoment(words:"Small print"), a, ReportMoment(words:"It is clearer now"), b]
  let blurry = ReportMoment(words:"It's blurry.")
  let same = ReportMoment(words:"Same target, clear.")
  var corrected = ReportMoment(words:"Blue")
  let stamp = corrected.date, noteID = corrected.id
  precondition(!corrected.correct("My PIN is 1234"))
  precondition(corrected.correct("It is not clear"))
  precondition(corrected.date == stamp && corrected.id == noteID && corrected.corrected == true)
  var imageMoment = b
  precondition(!imageMoment.correct("Blurry"))
  precondition(OpticalReview([b, corrected]).observations.first?.rating == "Blurry")
  precondition(OpticalReview([b, corrected, a, ReportMoment(words:"It looks clear")]).nextPrompt?.contains("same target") == true)
  precondition(OpticalReview([b, corrected, a, ReportMoment(words:"Same screen, it looks clear")]).comparisons.count == 1)
  precondition(OpticalReview([b, ReportMoment(words:"साफ नहीं दिख रहा है")]).observations.first?.rating == "Blurry")
  precondition(ReportIntent.parse("Photo le lo") == .photo)
  precondition(ReportIntent.parse("Don't take a pic") != .photo)
  precondition(OpticalReview(moments).taskNote == "Small print")
  let review = OpticalReview([b, blurry, a, same])
  precondition(review.comparisons.first?.contains("19 cm shorter") == true)
  precondition(review.recommendations.count == 2)
  precondition(OpticalReview([b, blurry, a, ReportMoment(words:"Clear")]).comparisons.isEmpty)
  precondition(OpticalReview([b, blurry, ReportMoment(), same]).comparisons.isEmpty)
  precondition(OpticalReview([b, blurry, a, same, blurry]).comparisons.isEmpty)
  precondition(OpticalReview([a, ReportMoment(words:"धुंधला है"), b, ReportMoment(words:"वही चीज़, साफ़ है")]).comparisons.first?.contains("19 cm longer") == true)
  precondition(OpticalReview([a, ReportMoment(words:"I am not sure it's clear")]).observations.first?.rating == nil)
  precondition(OpticalReview([]).observations.isEmpty)
  let session = try store.finishReport(moments,images:[a.id:photo,b.id:Data([4])])
  let recovered = try store.load().first!.moments!
  precondition(recovered.map(\.id) == moments.map(\.id))
  let image2 = try Data(contentsOf:store.reportPhoto(session,recovered[3]))
  precondition(image2 == Data([4]))
  precondition(SceneEvidence.match([("phone",0.29),("book",0.28)]) == nil)
  precondition(SceneEvidence.match([("room",0.35),("phone",0.25)]) == nil)
  precondition(SceneEvidence.match([("phone",0.30),("book",0.20)]) == "phone")
  let scene = SceneEvidence(labels: ["laptop"], textRegions: 2, dark: 2, bright: 18)
  let reading = OpticalReview([b, blurry], scenes: [b.id:scene])
  precondition(reading.recommendations.contains { $0.contains("51 cm") && $0.contains("reflections") })
  precondition(!OpticalReview([b], scenes: [b.id:scene]).recommendations.contains { $0.contains("reflections") })
  let header = "Eye SPH CYL AXIS ADD"
  let right = "OD −2.25 -1.00 090 +1.50"
  let draft = LensDraft.extract([[header, right, "OS +1.00 -0.50 45° +1.50"]])
  precondition(draft.valid && draft.fields[0] == "-2.25" && draft.fields[6] == "45")
  for bad in ["OD 2 -1 90 +1", "OD +2 -1 181 +1", "OD upload password", "OD -2 +1"] {
    precondition(!LensDraft.extract([[header, bad]]).valid)
  }
  precondition(!LensDraft.extract([[header, right, right]]).valid)
  precondition(!LensDraft.extract([[right]]).valid)
  let rx = Prescription(pages: [photo], wear: .other, checked: draft)
  try store.savePrescription(rx, for: session)
  let loadedRx = try DiaryStore(root: directory).prescription(session)
  precondition(loadedRx?.pages == [photo] && loadedRx?.wear == .other)
  let clinical = OpticalReview([ReportMoment(words:"Laptop"), b, blurry, a, same], prescription: loadedRx)
  precondition(clinical.explanation.contains(rx.context))
  precondition(loadedRx?.checked == draft && clinical.explanation.contains(draft.lines[0]))
  precondition(!review.explanation.contains(draft.lines[0]))
  precondition(clinical.recommendations.contains { $0.contains("zoom") })
  precondition(!review.explanation.contains(rx.context))
  try store.savePrescription(nil, for: session)
  let removedRx = try store.prescription(session)
  precondition(removedRx == nil)
  try store.savePrescription(rx, for: session)
  try store.delete(session)
  let deletedRx = try store.prescription(session)
  precondition(deletedRx == nil)
  do {
    _ = try store.finishReport(moments,images:[:])
    fatalError("Missing photo accepted")
  } catch DiaryError.invalidMedia {}
  let old = try store.save(
    note: "Menu was blurry", activity: .menu, photo: photo, clip: nil,
    date: now.addingTimeInterval(-10 * 86400))
  let current = try store.save(
    note: "Small laptop text", activity: .screen, photo: photo, clip: nil, date: now, cameraCM: 43)
  let items = try DiaryStore(root: directory).load()
  precondition(items.first?.cameraCM == 43 && items.last?.cameraCM == nil)
  precondition(items.map(\.id) == [current.id, old.id])
  let bytes = try Data(contentsOf: store.photo(current))
  precondition(bytes == photo)
  precondition(DiaryQuery.resolve("I can't read this menu") == .capture)
  precondition(DiaryQuery.resolve("Show my last vision entry") == .latest)
  precondition(DiaryQuery.resolve("मेरी रिपोर्ट दिखाओ") == .report)
  precondition(DiaryQuery.resolve("vision report dikhao") == .report)
  precondition(DiaryQuery.resolve("Show my last laptop entry") == .byActivity(.screen))
  precondition(DiaryQuery.resolve("where do I live") == nil)
  precondition(Activity.suggest("I struggle to read the laptop") == .screen)
  precondition(DiaryReport(items: items, now: now).entries.count == 1)
  precondition(DiaryReport(items: [], now: now).summary.contains("No entries"))
  for secret in ["OTP 3925", "my password is blue", "मेरा पिन है", "my PIN is one two three four"] {
    do {
      _ = try store.save(note: secret, activity: .other, photo: photo, clip: nil)
      fatalError("Sensitive note accepted")
    } catch DiaryError.invalidNote {}
  }
  let sample = directory.appendingPathComponent("sample.mov")
  do {
    _ = try store.save(note: "A clipped sign", activity: .sign, photo: photo, clip: sample)
    fatalError("Missing clip was accepted")
  } catch is CocoaError {}
  let afterFailure = try store.load()
  precondition(afterFailure.count == 2)
  try Data([9, 8, 7]).write(to: sample)
  let clip = try store.save(
    note: "The screen was blurry", activity: .screen, photo: photo, clip: sample)
  let report = DiaryReport(items: try store.load())
  precondition(report.hindiSummary.contains("स्क्रीन, 2"))
  let copied = try Data(contentsOf: store.video(clip))
  precondition(copied == Data([9, 8, 7]))
  try store.delete(clip)
  precondition(!FileManager.default.fileExists(atPath: store.video(clip).path))
  try store.delete(current)
  let remaining = try store.load()
  precondition(
    remaining.count == 1 && !FileManager.default.fileExists(atPath: store.photo(current).path))
  print("Diary checks passed · private storage, recall, date range, deletion and sensitive notes")
}
