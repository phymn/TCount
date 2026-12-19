import Foundation
import CoreML
import Vision

/// Shared Core ML configuration: Neural Engine + GPU + CPU, FP16-friendly.
enum CoreMLRuntime {
    static func makeConfiguration() -> MLModelConfiguration {
        let config = MLModelConfiguration()
        config.computeUnits = .all
        config.allowLowPrecisionAccumulationOnGPU = true
        return config
    }

    /// Optional bundled detector. Drop `PersonDetector.mlmodelc` into the app target after converting YOLOX.
    static func loadOptionalPersonModel() -> VNCoreMLModel? {
        let names = ["PersonDetector", "YOLOxPerson", "TCountPerson"]
        for name in names {
            if let url = Bundle.main.url(forResource: name, withExtension: "mlmodelc")
                ?? Bundle.main.url(forResource: name, withExtension: "mlmodel") {
                do {
                    let model = try MLModel(contentsOf: url, configuration: makeConfiguration())
                    return try VNCoreMLModel(for: model)
                } catch {
                    continue
                }
            }
        }
        return nil
    }
}
