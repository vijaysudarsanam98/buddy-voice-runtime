import Foundation

func testFrameMemory() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:folder) }
    let store = FrameStore(root:folder)
    try store.prepare()
    let bytes = Data([1,2,3])
    let first = try store.save(image:bytes,name:"Amber",location:"Rack B",existing:nil)
    let second = try store.save(image:bytes,name:"",location:"",existing:nil)
    let third = try store.save(image:bytes,name:"",location:"Counter",existing:first.frameID)
    let restarted = FrameStore(root:folder)
    let history = try restarted.history()
    precondition(history == [first,second,third])
    let savedImage = try Data(contentsOf:restarted.image(first))
    precondition(savedImage == bytes)
    precondition(FrameRecall.resolve("Where is Amber?",history:history) == .show(third))
    precondition(FrameRecall.resolve("Show my first pair",history:history) == .show(first))
    precondition(FrameRecall.resolve("दूसरा फ्रेम दिखाओ",history:history) == .show(second))
    precondition(FrameRecall.description(first,history:history).contains("Counter"))
    precondition(FrameRecall.description(second,history:history).contains("hasn’t been recorded"))
    precondition(FrameRecall.resolve("Show frame 85",history:history) == .message("I have no saved try-on numbered 85."))
    precondition(FrameRecall.resolve("How do glasses work?",history:history) == nil)
    precondition(FrameRecall.resolve("What is my name?",history:history) == nil)
    let other = try store.save(image:bytes,name:"Amber",location:"",existing:nil)
    guard case .message = FrameRecall.resolve("show Amber",history:history + [other]) else { fatalError("Ambiguous identity") }
    print("Frame persistence, image bytes, local recall, identity and location checks passed.")
}
