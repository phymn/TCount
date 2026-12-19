import Foundation
import CoreVideo
import ARKit
#if canImport(TCountCore)
import TCountCore
#endif

enum DepthSampler {
    static func depthMap(from frame: ARFrame, smoothed: Bool) -> DepthMap? {
        let data = smoothed ? (frame.smoothedSceneDepth ?? frame.sceneDepth) : (frame.sceneDepth ?? frame.smoothedSceneDepth)
        guard let data else { return nil }
        return depthMap(from: data.depthMap, confidence: data.confidenceMap)
    }

    static func depthMap(from depthBuffer: CVPixelBuffer, confidence: CVPixelBuffer?) -> DepthMap? {
        CVPixelBufferLockBaseAddress(depthBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depthBuffer, .readOnly) }
        let width = CVPixelBufferGetWidth(depthBuffer)
        let height = CVPixelBufferGetHeight(depthBuffer)
        guard let base = CVPixelBufferGetBaseAddress(depthBuffer) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(depthBuffer)
        var meters = Array(repeating: Float(0), count: width * height)
        for y in 0..<height {
            let row = base.advanced(by: y * stride).assumingMemoryBound(to: Float32.self)
            for x in 0..<width {
                meters[y * width + x] = row[x]
            }
        }

        var conf: [UInt8]?
        if let confidence {
            CVPixelBufferLockBaseAddress(confidence, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(confidence, .readOnly) }
            if let cBase = CVPixelBufferGetBaseAddress(confidence) {
                let cStride = CVPixelBufferGetBytesPerRow(confidence)
                var values = Array(repeating: UInt8(0), count: width * height)
                for y in 0..<height {
                    let row = cBase.advanced(by: y * cStride).assumingMemoryBound(to: UInt8.self)
                    for x in 0..<width {
                        values[y * width + x] = row[x]
                    }
                }
                conf = values
            }
        }
        return DepthMap(width: width, height: height, meters: meters, confidence: conf)
    }

    static func intrinsics(from frame: ARFrame) -> CameraIntrinsics {
        let k = frame.camera.intrinsics
        let res = frame.camera.imageResolution
        return CameraIntrinsics(
            fx: k.columns.0.x,
            fy: k.columns.1.y,
            cx: k.columns.2.x,
            cy: k.columns.2.y,
            imageWidth: Int(res.width),
            imageHeight: Int(res.height)
        )
    }
}
