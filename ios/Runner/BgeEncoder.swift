import Foundation
import CoreML

/// Offline BGE CLS encoder. Called on the same serial queue as speech.
enum BgeEncoder {
  private enum EncoderError: Error { case missingModel, invalidOutput }

  static func embed(ids: [NSNumber], mask: [NSNumber]) throws -> [Double] {
    guard let source = Bundle.main.url(forResource: "model", withExtension: "mlpackage", subdirectory: "BGE") else {
      throw EncoderError.missingModel
    }
    let files = FileManager.default
    let cache = try files.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
      .appendingPathComponent("anxinban-bge-v1.mlmodelc")
    if !files.fileExists(atPath: cache.path) {
      let compiled = try MLModel.compileModel(at: source)
      defer { try? files.removeItem(at: compiled) }
      try files.moveItem(at: compiled, to: cache)
    }
    let configuration = MLModelConfiguration()
    configuration.computeUnits = .cpuOnly
    let model: MLModel
    do {
      model = try MLModel(contentsOf: cache, configuration: configuration)
    } catch {
      try? files.removeItem(at: cache)
      throw error
    }
    let input = try MLMultiArray(shape: [1, 512], dataType: .int32)
    let attention = try MLMultiArray(shape: [1, 512], dataType: .int32)
    for i in 0..<512 {
      input[i] = ids[i]
      attention[i] = mask[i]
    }
    let features = try MLDictionaryFeatureProvider(dictionary: [
      "input_ids": input, "attention_mask": attention
    ])
    let prediction = try model.prediction(from: features)
    guard let hidden = prediction.featureValue(for: "last_hidden_state")?.multiArrayValue,
          hidden.shape.map({ $0.intValue }) == [1, 512, 512] else {
      throw EncoderError.invalidOutput
    }
    // The sentence embedding is the first token, not pooler_output.
    return (0..<512).map { hidden[[0, 0, NSNumber(value: $0)]].doubleValue }
  }
}
