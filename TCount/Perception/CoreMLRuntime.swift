import Foundation
import CoreML
import Vision
#if canImport(TCountCore)
import TCountCore
#endif

/// Loads the bundled person detector and applies the active compute backend.
enum CoreMLRuntime {
    static let bundledModelName = "PersonDetector"

    static func makeConfiguration(backend: ComputeBackend) -> MLModelConfiguration {
        let config = MLModelConfiguration()
        switch backend {
        case .neuralEngine:
            config.computeUnits = .cpuAndNeuralEngine
        case .gpu:
            config.computeUnits = .cpuAndGPU
        }
        config.allowLowPrecisionAccumulationOnGPU = true
        return config
    }

    static func modelURL() -> URL? {
        let bundles = [Bundle.main]
        for bundle in bundles {
            if let compiled = bundle.url(forResource: bundledModelName, withExtension: "mlmodelc") {
                return compiled
            }
            if let package = bundle.url(forResource: bundledModelName, withExtension: "mlpackage") {
                return package
            }
        }
        return nil
    }

    static func loadPersonModel(backend: ComputeBackend) -> MLModel? {
        guard let url = modelURL() else { return nil }
        return try? MLModel(contentsOf: url, configuration: makeConfiguration(backend: backend))
    }

    static func loadVisionModel(backend: ComputeBackend) -> VNCoreMLModel? {
        guard let model = loadPersonModel(backend: backend) else { return nil }
        return try? VNCoreMLModel(for: model)
    }
}
