import Foundation
import CoreML

// CLIP vocabulary IDs for the fixed whole words in "a photo of ...".
let prompts = [
  "laptop screen": [10464,3750], "monitor": [10198], "phone": [1951], "tablet": [12494],
  "printed page": [7978,2504], "book": [1116], "newspaper": [8786], "street sign": [2012,2292],
  "package label": [7053,9093], "food": [1559], "face": [1710], "room": [1530],
  "outdoor scene": [6368,3562], "object": [14115]
]
let config = MLModelConfiguration()
config.computeUnits = .cpuOnly
let model = try MLModel(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]), configuration: config)
var vectors = [String:[Float]]()
for (label, ids) in prompts {
  let ids = [49406,320,1125,539] + ids + [49407]
  let input = try MLMultiArray(shape:[1,77], dataType:.int32)
  for i in 0..<77 { input[i] = NSNumber(value:i < ids.count ? ids[i] : 0) }
  let values = try MLDictionaryFeatureProvider(dictionary:["input_ids":input])
  guard let vector = try model.prediction(from:values).featureValue(for:"embedding")?.multiArrayValue,
    vector.count == 512 else { throw CocoaError(.fileReadCorruptFile) }
  let raw = (0..<512).map { vector[$0].floatValue }
  let length = sqrt(raw.reduce(Float.zero) { $0 + $1 * $1 })
  guard length.isFinite && length > 0 else { throw CocoaError(.fileReadCorruptFile) }
  vectors[label] = raw.map { $0 / length }
}
try JSONEncoder().encode(vectors).write(to:URL(fileURLWithPath:CommandLine.arguments[2]),options:.atomic)
print("Encoded",vectors.count,"scene descriptions")
