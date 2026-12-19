import SwiftUI
import UIKit

struct FrameCapture: View {
    let image: UIImage
    let history: [FrameTry]
    let save: (Data,String,String,UUID?) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var place = ""
    @State private var existing: UUID?
    @State private var error = ""
    var identities: [FrameTry] {
        var seen = Set<UUID>()
        return history.filter { seen.insert($0.frameID).inserted }
    }
    var body: some View {
        NavigationStack {
            Form {
                Image(uiImage:image).resizable().scaledToFit().frame(maxHeight:230)
                Picker("Identity",selection:$existing) {
                    Text("New frame").tag(nil as UUID?)
                    ForEach(identities) { item in
                        Text("\(item.name) · #\(item.sequence)").tag(Optional(item.frameID))
                    }
                }
                if existing == nil { TextField("Frame name or model (optional)",text:$name) }
                TextField("Where did you see it? e.g. rack B",text:$place)
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
            }.navigationTitle("Remember frame")
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement:.confirmationAction) {
                        Button("Save") {
                            let scale = min(1, 1280 / max(image.size.width,image.size.height,1))
                            let size = CGSize(width:image.size.width*scale,height:image.size.height*scale)
                            let format = UIGraphicsImageRendererFormat()
                            format.scale = 1
                            let jpeg = UIGraphicsImageRenderer(size:size,format:format).jpegData(withCompressionQuality:0.8) { _ in
                                image.draw(in:CGRect(origin:.zero,size:size))
                            }
                            do { try save(jpeg,name,place,existing); dismiss() }
                            catch { self.error = "Could not save this frame. Please try again." }
                        }
                    }
                }
        }
    }
}
